#include "core.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "denormals.h"

namespace zk {

namespace {
constexpr int kMasterControl = 32;   // samples between master filter updates
}

Core::Core(double sampleRate)
    : sampleRate_(sampleRate), clockEvery_(std::max<std::uint64_t>(1, static_cast<std::uint64_t>(sampleRate / 100.0))) {
  for (Track& t : tracks_) {
    t.sampler.prepare(sampleRate);
    t.clips.prepare(sampleRate);
    t.fx.prepare(sampleRate);
    t.gain.prepare(sampleRate, 0.015);
    t.pan.prepare(sampleRate, 0.015);
    t.gain.set(1.f);
    t.pan.set(0.f);
  }
  comp_.prepare(sampleRate, false);   // no look-ahead: it would put instruments behind audio tracks
  comp_.set(-14.f, 4.f, 30.f, 0.003, 0.25);   // Web Audio's defaults, but for the threshold and ratio
  for (Smoothed* s : {&lpHz_, &hpHz_, &outGain_, &clickGain_}) s->prepare(sampleRate, 0.02);
  lpHz_.set(20000.f);
  hpHz_.set(10.f);
  outGain_.set(1.f);
  clickGain_.set(0.18f * 0.25f);
  clicks_.prepare(sampleRate);
  nextClock_ = clockEvery_;
}

bool Core::send(const ZkCommand& command) {
  std::lock_guard<std::mutex> lock(sendLock_);
  return commands_.push(command);
}

bool Core::poll(ZkEvent& event) noexcept { return events_.pop(event); }

void Core::clock(std::uint64_t& frame, double& hostSeconds) const noexcept {
  for (;;) {
    const std::uint32_t s0 = clockSeq_.load(std::memory_order_acquire);
    if (s0 & 1u) continue;
    frame = clockFrame_.load(std::memory_order_relaxed);
    hostSeconds = clockHost_.load(std::memory_order_relaxed);
    std::atomic_thread_fence(std::memory_order_acquire);
    if (clockSeq_.load(std::memory_order_relaxed) == s0) return;
  }
}

// ---- the scheduler ---------------------------------------------------------------------------------

bool Core::schedule(Timed t) noexcept {
  if (heapSize_ == kHeap) return false;
  t.seq = seq_++;
  heap_[heapSize_] = t;
  heapUp(heapSize_++);
  return true;
}

static bool before(const auto& a, const auto& b) { return a.frame != b.frame ? a.frame < b.frame : a.seq < b.seq; }

void Core::heapUp(std::size_t i) noexcept {
  while (i > 0) {
    const std::size_t p = (i - 1) / 2;
    if (!before(heap_[i], heap_[p])) break;
    std::swap(heap_[i], heap_[p]);
    i = p;
  }
}

void Core::heapDown(std::size_t i) noexcept {
  for (;;) {
    const std::size_t l = 2 * i + 1, r = l + 1;
    std::size_t m = i;
    if (l < heapSize_ && before(heap_[l], heap_[m])) m = l;
    if (r < heapSize_ && before(heap_[r], heap_[m])) m = r;
    if (m == i) return;
    std::swap(heap_[i], heap_[m]);
    i = m;
  }
}

Core::Timed Core::heapPop() noexcept {
  Timed top = heap_[0];
  heap_[0] = heap_[--heapSize_];
  if (heapSize_) heapDown(0);
  return top;
}

// ---- commands --------------------------------------------------------------------------------------

void Core::startNote(Track& tr, int track, int note, float vel, std::uint32_t id, bool scheduled) noexcept {
  (void)track;
  switch (tr.kind) {
    case ZK_INST_SAMPLER: tr.sampler.notePitched(tr.samples, note, vel, tr.release, id, scheduled); break;
    case ZK_INST_KIT: tr.sampler.noteKit(tr.samples, note, vel, id, scheduled); break;
    case ZK_INST_PLUGIN: if (tr.plugin) tr.plugin->noteOn(note, vel, id, scheduled); break;
    default: break;   // audio tracks and MIDI tracks don't play notes here
  }
}

void Core::releaseVoice(Track& tr, std::uint32_t id) noexcept {
  tr.sampler.release(id);
  if (tr.plugin) tr.plugin->release(id);
  if (tr.lastPlugin) tr.lastPlugin->release(id);
}

void Core::killLive(Track& tr) noexcept {
  for (std::uint32_t& id : tr.live) {
    if (!id) continue;
    releaseVoice(tr, id);
    id = 0;
  }
}

void Core::setMasterFilter(float v) noexcept {
  // Like a DJ mixer's: 0.5 is open, below it a low-pass closes down to 60 Hz, above it a
  // high-pass opens up to 8 kHz (exponential, so it sweeps evenly by ear).
  const double d = clamp01(v) - 0.5;
  lpHz_.target(static_cast<float>(d < 0 ? 60.0 * std::pow(20000.0 / 60.0, 1 + d * 2) : 20000.0));
  hpHz_.target(static_cast<float>(d > 0 ? 10.0 * std::pow(8000.0 / 10.0, d * 2) : 10.0));
}

void Core::apply(const ZkCommand& c) noexcept {
  const bool hasTrack = c.track >= 0 && c.track < ZK_TRACKS;
  Track* tr = hasTrack ? &tracks_[static_cast<std::size_t>(c.track)] : nullptr;
  switch (c.type) {
    case ZK_CMD_NOTE_ON: {
      if (!tr || c.note < 0 || c.note > 127) break;
      auto& slot = tr->live[static_cast<std::size_t>(c.note)];
      if (slot) releaseVoice(*tr, slot);           // the same key again: restart it
      slot = ++nextId_;
      startNote(*tr, c.track, c.note, std::clamp(c.value, 0.f, 127.f), slot, false);
      break;
    }
    case ZK_CMD_NOTE_OFF: {
      if (!tr || c.note < 0 || c.note > 127) break;
      auto& slot = tr->live[static_cast<std::size_t>(c.note)];
      if (slot) releaseVoice(*tr, slot);
      slot = 0;
      break;
    }
    case ZK_CMD_PLAY_NOTE:
      if (!tr || c.note < 0 || c.note > 127) break;
      if (!schedule(Timed{c.frame, 0, std::max(c.frame2, c.frame), 0, NoteStart, static_cast<std::uint8_t>(c.track),
                          static_cast<std::int16_t>(c.note), std::clamp(c.value, 0.f, 127.f), nullptr}))
        ++dropped_;
      break;
    case ZK_CMD_PLAY_CLIP:
      if (!tr || !c.ptr) break;
      if (!schedule(Timed{c.frame, 0, c.frame2, 0, ClipStart, static_cast<std::uint8_t>(c.track), 0, 0.f, static_cast<const ZkSamples*>(c.ptr)}))
        ++dropped_;
      break;
    case ZK_CMD_CLICK:
      if (!schedule(Timed{c.frame, 0, 0, 0, ClickAt, 0, static_cast<std::int16_t>(c.a), 0.f, nullptr})) ++dropped_;
      break;
    case ZK_CMD_CANCEL_SCHEDULED:
      heapSize_ = 0;
      for (Track& t : tracks_) {
        t.sampler.kill(true);
        t.clips.kill();
        if (t.plugin) t.plugin->kill(true);
        if (t.lastPlugin) t.lastPlugin->kill(true);
      }
      clicks_.kill();
      break;
    case ZK_CMD_ALL_OFF:
      for (Track& t : tracks_) killLive(t);
      break;
    case ZK_CMD_SAMPLER_RELEASE:
      if (tr && std::isfinite(c.value) && c.value > 0) tr->release = c.value;
      break;
    case ZK_CMD_SET_INSTRUMENT: {
      if (!tr) break;
      killLive(*tr);
      Plugin* next = c.a == ZK_INST_PLUGIN && c.ptr ? static_cast<ZkPlugin*>(c.ptr)->impl.get() : nullptr;
      if (tr->plugin && tr->plugin != next) {
        if (tr->lastPlugin && tr->lastPlugin != next) tr->lastPlugin->kill(false);
        tr->lastPlugin = tr->plugin;
      }
      if (tr->lastPlugin == next) tr->lastPlugin = nullptr;
      tr->plugin = next;
      if (next) next->setTempo(bpm_);
      tr->kind = static_cast<ZkInstrumentKind>(c.a);
      tr->samples = c.a == ZK_INST_SAMPLER || c.a == ZK_INST_KIT ? static_cast<const ZkSamples*>(c.ptr) : nullptr;
      tr->release = std::isfinite(c.value) && c.value > 0 ? c.value : 0.5f;
      break;
    }
    case ZK_CMD_TRACK_GAIN:
      if (tr && std::isfinite(c.value)) tr->gain.target(std::max(0.f, c.value));
      break;
    case ZK_CMD_TRACK_PAN:
      if (tr && std::isfinite(c.value)) tr->pan.target(std::clamp(c.value, -1.f, 1.f));
      break;
    case ZK_CMD_PLUGIN_PARAM:
      if (c.ptr) static_cast<ZkPlugin*>(c.ptr)->impl->setParam(c.a, c.value);
      break;
    case ZK_CMD_FX_PARAM:
      if (tr) tr->fx.setParam(c.a, c.value);
      break;
    case ZK_CMD_TEMPO:
      if (!std::isfinite(c.value) || c.value <= 0) break;
      bpm_ = c.value;
      for (Track& t : tracks_) {
        t.fx.setTempo(bpm_);
        if (t.plugin) t.plugin->setTempo(bpm_);
        if (t.lastPlugin) t.lastPlugin->setTempo(bpm_);
      }
      break;
    case ZK_CMD_CLICK_LEVEL:
      if (std::isfinite(c.value)) clickGain_.target(0.18f * clamp01(c.value) * clamp01(c.value));
      break;
    case ZK_CMD_MASTER_FILTER:
      if (std::isfinite(c.value)) setMasterFilter(c.value);
      break;
    case ZK_CMD_MASTER_GAIN:
      if (std::isfinite(c.value)) outGain_.target(std::max(0.f, c.value));
      break;
    case ZK_CMD_RETIRE_SAMPLES: {
      const auto* s = static_cast<const ZkSamples*>(c.ptr);
      if (!s) break;
      for (Track& t : tracks_) {
        t.sampler.killSet(s);
        t.clips.killSet(s);
        if (t.samples == s) { t.samples = nullptr; t.kind = ZK_INST_NONE; }
      }
      std::size_t w = 0;                            // and anything scheduled with it
      for (std::size_t i = 0; i < heapSize_; ++i)
        if (heap_[i].clip != s) heap_[w++] = heap_[i];
      if (w != heapSize_) {
        heapSize_ = w;
        for (std::size_t i = heapSize_ / 2 + 1; i-- > 0;) heapDown(i);
      }
      if (retiredCount_ < static_cast<int>(retired_.size())) retired_[static_cast<std::size_t>(retiredCount_++)] = s;
      break;
    }
    default:
      break;   // unknown commands are ignored, so an older core never misreads a newer app
  }
}

void Core::fire(const Timed& t, std::uint64_t now) noexcept {
  Track& tr = tracks_[t.track];
  switch (t.type) {
    case NoteStart: {
      const std::uint32_t id = ++nextId_;
      startNote(tr, t.track, t.note, t.vel, id, true);
      if (tr.kind != ZK_INST_KIT) {
        Timed end{};
        end.frame = t.off;
        end.type = NoteEnd;
        end.track = t.track;
        end.id = id;
        if (!schedule(end)) releaseVoice(tr, id);   // no room: let go now rather than hang
      }
      break;
    }
    case NoteEnd:
      releaseVoice(tr, t.id);
      break;
    case ClipStart: {
      const std::int64_t late = now > t.frame ? static_cast<std::int64_t>(now - t.frame) : 0;   // joins part-way
      tr.clips.play(t.clip, static_cast<std::int64_t>(t.off) + late);
      break;
    }
    case ClickAt:
      clicks_.play(t.note != 0);
      break;
    default:
      break;
  }
}

// ---- rendering --------------------------------------------------------------------------------------

void Core::render(float* left, float* right, int frames, double hostSeconds) noexcept {
  FlushDenormals ftz;
  clockSeq_.fetch_add(1, std::memory_order_acq_rel);
  clockFrame_.store(frame_, std::memory_order_relaxed);
  clockHost_.store(hostSeconds, std::memory_order_relaxed);
  clockSeq_.fetch_add(1, std::memory_order_release);

  ZkCommand c;
  while (commands_.pop(c)) apply(c);

  int pos = 0;
  while (pos < frames) {
    while (heapSize_ && heap_[0].frame <= frame_) fire(heapPop(), frame_);
    int n = std::min(frames - pos, kMaxBlock);
    if (heapSize_) n = static_cast<int>(std::min<std::uint64_t>(static_cast<std::uint64_t>(n), heap_[0].frame - frame_));
    renderSegment(left + pos, right + pos, n);
    pos += n;
  }

  while (retiredCount_ > 0) {
    ZkEvent e{};
    e.type = ZK_EVT_RETIRED;
    e.ptr = const_cast<ZkSamples*>(retired_[static_cast<std::size_t>(retiredCount_ - 1)]);
    if (!events_.push(e)) break;
    --retiredCount_;
  }
}

void Core::renderSegment(float* left, float* right, int frames) noexcept {
  const auto bytes = static_cast<std::size_t>(frames) * sizeof(float);
  std::memset(masterL_, 0, bytes);
  std::memset(masterR_, 0, bytes);
  std::memset(musicL_, 0, bytes);
  std::memset(musicR_, 0, bytes);
  std::memset(click_, 0, bytes);

  for (Track& t : tracks_) {
    std::memset(trackL_, 0, bytes);
    std::memset(trackR_, 0, bytes);
    bool sounding = false, stereo = false;
    if (t.sampler.active()) { stereo |= t.sampler.render(trackL_, trackR_, frames); sounding = true; }
    if (t.clips.active()) { stereo |= t.clips.render(trackL_, trackR_, frames); sounding = true; }
    if (t.plugin && t.plugin->active()) { stereo |= t.plugin->render(trackL_, trackR_, frames); sounding = true; }
    if (t.lastPlugin) {
      if (t.lastPlugin->active()) { stereo |= t.lastPlugin->render(trackL_, trackR_, frames); sounding = true; }
      else t.lastPlugin = nullptr;
    }
    if (!sounding && !t.fx.anyOn()) {               // silent: just keep its smoothing moving
      t.gain.advance(frames);
      t.pan.advance(frames);
      continue;
    }
    // Volume, then the FX, then the stereo position (a mono sound pans with Web Audio's law).
    for (int i = 0; i < frames; ++i) {
      const float g = t.gain.next();
      trackL_[i] *= g;
      trackR_[i] *= g;
    }
    stereo = t.fx.process(trackL_, trackR_, frames, stereo);
    float* outL = t.kind == ZK_INST_AUDIO ? musicL_ : masterL_;
    float* outR = t.kind == ZK_INST_AUDIO ? musicR_ : masterR_;
    float pk = t.peak;
    for (int i = 0; i < frames; ++i) {
      const float p = t.pan.next();
      float l, r;
      if (stereo) panStereo(p, trackL_[i], trackR_[i], l, r);
      else {
        const float x = (p + 1.f) * 0.5f * static_cast<float>(kPi) / 2.f;
        l = trackL_[i] * std::cos(x);
        r = trackL_[i] * std::sin(x);
      }
      outL[i] += l;
      outR[i] += r;
      pk = std::max(pk, std::max(std::fabs(l), std::fabs(r)));
    }
    t.peak = pk;
  }

  clicks_.render(click_, frames);

  // The master stage.
  for (int i0 = 0; i0 < frames; i0 += kMasterControl) {
    const int n = std::min(kMasterControl, frames - i0);
    lp_.set(FilterType::Lowpass, sampleRate_, lpHz_.advance(n), 1.0);
    hp_.set(FilterType::Highpass, sampleRate_, hpHz_.advance(n), 1.0);
    for (int i = i0; i < i0 + n; ++i) {
      float ml = masterL_[i] * 0.2f, mr = masterR_[i] * 0.2f;
      comp_.process(ml, mr);
      float l = ml + musicL_[i], r = mr + musicR_[i];
      l = hp_.process(hpL_, lp_.process(lpL_, l));
      r = hp_.process(hpR_, lp_.process(lpR_, r));
      const float g = outGain_.next();
      const float ck = click_[i] * clickGain_.next();
      left[i] = l * g + ck;
      right[i] = r * g + ck;
    }
  }
  meter(left, right, frames);
}

// Peaks over each ~10ms window, then a clock event the app uses for the playhead and meters.
void Core::meter(const float* left, const float* right, int frames) noexcept {
  int i = 0;
  while (i < frames) {
    const auto untilClock = static_cast<int>(std::min<std::uint64_t>(nextClock_ - frame_, static_cast<std::uint64_t>(frames - i)));
    for (int j = i; j < i + untilClock; ++j) {
      peakL_ = std::max(peakL_, std::fabs(left[j]));
      peakR_ = std::max(peakR_, std::fabs(right[j]));
    }
    i += untilClock;
    frame_ += static_cast<std::uint64_t>(untilClock);
    if (frame_ == nextClock_) {
      ZkEvent e{};
      e.type = ZK_EVT_CLOCK;
      e.dropped = dropped_;
      e.frame = frame_;
      e.peak_l = peakL_;
      e.peak_r = peakR_;
      for (int t = 0; t < ZK_TRACKS; ++t) {
        e.track_peak[t] = tracks_[static_cast<std::size_t>(t)].peak;
        tracks_[static_cast<std::size_t>(t)].peak = 0.f;
      }
      if (events_.push(e)) dropped_ = 0;
      else ++dropped_;
      peakL_ = peakR_ = 0.f;
      nextClock_ += clockEvery_;
    }
  }
}

}  // namespace zk
