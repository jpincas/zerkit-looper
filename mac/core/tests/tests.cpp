// Core tests: no framework, run with `ctest` or ./zk-tests. Each test is a function; CHECK records
// a failure and carries on.
#include <atomic>
#include <cmath>
#include <cstdio>
#include <functional>
#include <random>
#include <thread>
#include <vector>

#include "fx.h"
#include "spsc.h"
#include "synth.h"
#include "zerkit.h"

namespace {

int failures = 0;

#define CHECK(cond)                                                            \
  do {                                                                         \
    if (!(cond)) {                                                             \
      ++failures;                                                              \
      std::fprintf(stderr, "  FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);   \
    }                                                                          \
  } while (0)

constexpr int kRate = 48000;

struct Buf {
  std::vector<float> l, r;
  explicit Buf(int n) : l(static_cast<std::size_t>(n)), r(static_cast<std::size_t>(n)) {}
  int size() const { return static_cast<int>(l.size()); }
  float peak(int from = 0, int to = -1) const {
    if (to < 0) to = size();
    float p = 0.f;
    for (int i = from; i < to; ++i) p = std::fmax(p, std::fmax(std::fabs(l[static_cast<std::size_t>(i)]), std::fabs(r[static_cast<std::size_t>(i)])));
    return p;
  }
  bool finite() const {
    for (std::size_t i = 0; i < l.size(); ++i)
      if (!std::isfinite(l[i]) || !std::isfinite(r[i])) return false;
    return true;
  }
  int firstSound(float above = 0.f) const {
    for (int i = 0; i < size(); ++i)
      if (std::fabs(l[static_cast<std::size_t>(i)]) > above || std::fabs(r[static_cast<std::size_t>(i)]) > above) return i;
    return -1;
  }
  // Rising zero crossings of the left channel in [from, to).
  int crossings(int from, int to) const {
    int n = 0;
    for (int i = from + 1; i < to; ++i) n += l[static_cast<std::size_t>(i - 1)] < 0.f && l[static_cast<std::size_t>(i)] >= 0.f;
    return n;
  }
};

// Renders `frames` from `from` in blocks of `block`, like a device would. Polls nothing.
void render(ZkCore* c, Buf& b, int from, int frames, int block = 128) {
  for (int i = from; i < from + frames; i += block) {
    const int n = std::min(block, from + frames - i);
    zk_core_render(c, &b.l[static_cast<std::size_t>(i)], &b.r[static_cast<std::size_t>(i)], n, i / double(kRate));
  }
}

bool send(ZkCore* c, ZkCommand cmd) { return zk_core_send(c, &cmd); }
ZkCommand cmd(ZkCommandType type, int track = 0, int note = 0, float value = 0.f) {
  ZkCommand c{};
  c.type = static_cast<uint32_t>(type);
  c.track = track;
  c.note = note;
  c.value = value;
  return c;
}
ZkCommand playNote(int track, int note, float vel, uint64_t on, uint64_t off) {
  ZkCommand c = cmd(ZK_CMD_PLAY_NOTE, track, note, vel);
  c.frame = on;
  c.frame2 = off;
  return c;
}

void drain(ZkCore* c) {
  for (ZkEvent e; zk_core_poll(c, &e);) {}
}

// A sampled sine, recorded at `root`, as a sampled instrument.
ZkSamples* sineSet(int root, double seconds = 2.0) {
  std::vector<float> s(static_cast<std::size_t>(kRate * seconds));
  const double hz = 440.0 * std::exp2((root - 69) / 12.0);
  for (std::size_t i = 0; i < s.size(); ++i) s[i] = 0.5f * static_cast<float>(std::sin(2 * M_PI * hz * static_cast<double>(i) / kRate));
  ZkSamples* set = zk_samples_create(1);
  zk_samples_set_zone(set, 0, s.data(), nullptr, static_cast<int64_t>(s.size()), kRate, root, 0, 127, 0, 127);
  return set;
}

// A kit: a block of DC on note 36, so the first sample it plays is easy to find.
ZkSamples* dcKit() {
  std::vector<float> s(4800, 1.f);
  ZkSamples* set = zk_samples_create(1);
  zk_samples_set_zone(set, 0, s.data(), s.data(), 4800, kRate, 36, 36, 36, 0, 127);
  return set;
}

void useSamples(ZkCore* c, int track, ZkInstrumentKind kind, ZkSamples* s, float release = 0.3f) {
  ZkCommand x = cmd(ZK_CMD_SET_INSTRUMENT, track);
  x.a = kind;
  x.ptr = s;
  x.value = release;
  send(c, x);
}

void usePlugin(ZkCore* c, int track, ZkPlugin* p) {
  ZkCommand x = cmd(ZK_CMD_SET_INSTRUMENT, track);
  x.a = ZK_INST_PLUGIN;
  x.ptr = p;
  send(c, x);
}

void param(ZkCore* c, ZkPlugin* p, int index, float v) {
  ZkCommand x = cmd(ZK_CMD_PLUGIN_PARAM);
  x.ptr = p;
  x.a = index;
  x.value = v;
  send(c, x);
}

// ---- queue ------------------------------------------------------------------------------------

void spscOrderAndFull() {
  zk::Spsc<int, 8> q;
  int v = 0;
  CHECK(!q.pop(v));
  for (int i = 0; i < 8; ++i) CHECK(q.push(i));
  CHECK(!q.push(99));
  for (int i = 0; i < 8; ++i) CHECK(q.pop(v) && v == i);
  CHECK(!q.pop(v));
  for (int round = 0; round < 100; ++round) {
    CHECK(q.push(round));
    CHECK(q.pop(v) && v == round);
  }
}

void spscThreaded() {
  static zk::Spsc<std::uint64_t, 1024> q;
  constexpr std::uint64_t kCount = 2'000'000;
  std::thread producer([] {
    for (std::uint64_t i = 0; i < kCount;)
      if (q.push(i)) ++i;
  });
  std::uint64_t expect = 0, v;
  bool inOrder = true;
  while (expect < kCount)
    if (q.pop(v)) inOrder &= (v == expect++);
  producer.join();
  CHECK(inOrder);
}

// ---- core -------------------------------------------------------------------------------------

void createRejectsBadRates() {
  CHECK(zk_core_create(0) == nullptr);
  CHECK(zk_core_create(-48000) == nullptr);
  CHECK(zk_core_create(NAN) == nullptr);
  CHECK(zk_core_create(1e7) == nullptr);
  CHECK(zk_plugin_create(99, kRate) == nullptr);
  ZkCore* c = zk_core_create(44100);
  CHECK(c && zk_core_sample_rate(c) == 44100);
  zk_core_destroy(c);
  zk_core_destroy(nullptr);
}

void silentWithoutNotes() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  render(c, b, 0, kRate);
  CHECK(b.peak() == 0.f);
  zk_core_destroy(c);
}

// A sample recorded at A4 played an octave up comes out at 880 Hz.
void samplerRepitches() {
  ZkCore* c = zk_core_create(kRate);
  ZkSamples* s = sineSet(69);
  useSamples(c, 0, ZK_INST_SAMPLER, s);
  send(c, cmd(ZK_CMD_NOTE_ON, 0, 81, 127));
  Buf b(kRate / 2);
  render(c, b, 0, kRate / 2);
  const int n = b.crossings(kRate / 10, kRate / 10 + kRate / 4);   // a quarter second
  CHECK(std::abs(n - 220) <= 1);
  zk_core_destroy(c);
  zk_samples_destroy(s);
}

// A note from a loop lands on its exact frame, whatever the device's block size.
void scheduledNotesAreSampleAccurate() {
  for (int block : {128, 37, 512}) {
    ZkCore* c = zk_core_create(kRate);
    ZkSamples* kit = dcKit();
    useSamples(c, 4, ZK_INST_KIT, kit);
    send(c, playNote(4, 36, 127, 1000, 1100));
    Buf b(4000);
    render(c, b, 0, 4000, block);
    CHECK(b.firstSound() == 1000);
    zk_core_destroy(c);
    zk_samples_destroy(kit);
  }
}

// A note scheduled in the past plays at once (as audio.js did with Math.max(on, now)).
void lateNotesPlayAtOnce() {
  ZkCore* c = zk_core_create(kRate);
  ZkSamples* kit = dcKit();
  useSamples(c, 0, ZK_INST_KIT, kit);
  Buf b(4000);
  render(c, b, 0, 2000);
  send(c, playNote(0, 36, 127, 500, 600));
  render(c, b, 2000, 2000);
  CHECK(b.firstSound() == 2000);
  zk_core_destroy(c);
  zk_samples_destroy(kit);
}

// Cancel stops what the loops scheduled; a key still held keeps sounding.
void cancelKeepsLiveNotes() {
  ZkCore* c = zk_core_create(kRate);
  ZkSamples* s = sineSet(60);
  useSamples(c, 0, ZK_INST_SAMPLER, s);
  useSamples(c, 1, ZK_INST_SAMPLER, s);
  send(c, playNote(0, 60, 127, 0, kRate));        // track 0: from a loop
  send(c, cmd(ZK_CMD_NOTE_ON, 1, 64, 127));       // track 1: a key held down
  Buf b(kRate);
  render(c, b, 0, kRate / 4);
  send(c, cmd(ZK_CMD_TRACK_GAIN, 1, 0, 0.f));     // listen to track 0 only
  render(c, b, kRate / 4, kRate / 8);
  CHECK(b.peak(kRate / 4 + kRate / 16, kRate / 4 + kRate / 8) > 0.01f);
  send(c, cmd(ZK_CMD_CANCEL_SCHEDULED));
  render(c, b, kRate / 4 + kRate / 8, kRate / 8);
  CHECK(b.peak(kRate / 4 + kRate / 8 + kRate / 20, kRate / 2) < 1e-4f);  // track 0 gone (filter tails aside)
  send(c, cmd(ZK_CMD_TRACK_GAIN, 0, 0, 0.f));
  send(c, cmd(ZK_CMD_TRACK_GAIN, 1, 0, 1.f));
  render(c, b, kRate / 2, kRate / 4);
  CHECK(b.peak(kRate / 2 + kRate / 8, kRate * 3 / 4) > 0.01f);          // track 1 still held
  zk_core_destroy(c);
  zk_samples_destroy(s);
}

void noteOffReleasesToSilence() {
  ZkCore* c = zk_core_create(kRate);
  ZkSamples* s = sineSet(60);
  useSamples(c, 0, ZK_INST_SAMPLER, s, 0.2f);
  Buf b(kRate);
  send(c, cmd(ZK_CMD_NOTE_ON, 0, 60, 100));
  render(c, b, 0, kRate / 4);
  send(c, cmd(ZK_CMD_NOTE_OFF, 0, 60));
  render(c, b, kRate / 4, kRate * 3 / 4);
  CHECK(b.peak(kRate / 4, kRate / 4 + 200) > 0.f);                       // fading
  CHECK(b.peak(kRate / 4 + static_cast<int>(0.2 * 1.5 * kRate) + 600) < 1e-4f);
  zk_core_destroy(c);
  zk_samples_destroy(s);
}

void clicksAndMasterControls() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  send(c, cmd(ZK_CMD_CLICK_LEVEL, 0, 0, 1.f));
  ZkCommand k = cmd(ZK_CMD_CLICK);
  k.a = 1;
  k.frame = 4800;
  send(c, k);
  render(c, b, 0, kRate / 2);
  CHECK(b.firstSound() >= 4800 && b.firstSound() < 4810);
  CHECK(b.peak() > 0.05f && b.peak() < 0.3f);
  CHECK(b.peak(4800 + 3000) < 1e-3f);                                    // over at 60ms
  ZkSamples* s = sineSet(60);
  useSamples(c, 0, ZK_INST_SAMPLER, s);
  for (float f : {0.f, 1.f, 0.5f}) send(c, cmd(ZK_CMD_MASTER_FILTER, 0, 0, f));
  send(c, cmd(ZK_CMD_MASTER_FILTER, 0, 0, NAN));
  send(c, cmd(ZK_CMD_MASTER_GAIN, 0, 0, INFINITY));
  send(c, cmd(ZK_CMD_NOTE_ON, 0, 60, 100));
  render(c, b, kRate / 2, kRate / 2);
  CHECK(b.finite());
  zk_core_destroy(c);
  zk_samples_destroy(s);
}

// The synth in each mode, with the controls thrown about: it makes sound, stays finite and
// bounded, and goes quiet once the notes are let go.
void synthModesAndRandomSettings() {
  std::mt19937 rng(7);
  std::uniform_real_distribution<float> u(0.f, 1.f);
  for (int mode = 0; mode < 3; ++mode) {
    ZkCore* c = zk_core_create(kRate);
    ZkPlugin* p = zk_plugin_create(ZK_PLUGIN_SYNTH, kRate);
    usePlugin(c, 0, p);
    param(c, p, ZK_SYNTH_MODE, static_cast<float>(mode));
    param(c, p, ZK_SYNTH_GLIDE, 0.3f);
    param(c, p, 0, 1);                                            // the saw on
    Buf b(kRate * 4);
    for (int k = 0; k < 20; ++k) send(c, cmd(ZK_CMD_NOTE_ON, 0, 40 + k, 100));
    render(c, b, 0, kRate / 2);
    CHECK(b.peak(0, kRate / 2) > 0.01f);
    for (int step = 0; step < 20; ++step) {
      for (int i = 0; i < ZK_SYNTH_PARAMS; ++i) param(c, p, i, i == ZK_SYNTH_MODE ? static_cast<float>(mode) : u(rng));
      send(c, cmd(ZK_CMD_NOTE_ON, 0, 30 + step * 3, 127));
      if (step % 3 == 0) send(c, cmd(ZK_CMD_NOTE_OFF, 0, 30 + (step - 1) * 3));
      render(c, b, kRate / 2 + step * kRate / 20, kRate / 20);
    }
    for (int n = 0; n < 128; ++n) send(c, cmd(ZK_CMD_NOTE_OFF, 0, n));
    // Short release and no LFO, so it's quiet well before the end.
    param(c, p, 6 * 5 + 0, 1);
    param(c, p, 6 * 5 + 4, 0.f);
    param(c, p, 7 * 5 + 0, 0);
    render(c, b, kRate / 2 + kRate, kRate * 4 - kRate * 3 / 2);
    CHECK(b.finite());
    CHECK(b.peak() < 4.f);
    CHECK(b.peak(kRate * 3) < 1e-4f);
    zk_core_destroy(c);
    zk_plugin_destroy(p);
  }
}

// Poly: never more than 16 notes sound at once.
void synthVoiceLimit() {
  zk::Synth s(kRate);
  for (int n = 0; n < 30; ++n) s.noteOn(40 + n, 100, static_cast<std::uint32_t>(n + 1), false);
  CHECK(s.voicesSounding() == 16);
  float l[256] = {}, r[256] = {};
  s.render(l, r, 256);
  s.kill(false);
  CHECK(s.voicesSounding() == 0);
}

// The synth plays in tune: a saw an octave down from A4, and the sine.
void synthPitch() {
  ZkCore* c = zk_core_create(kRate);
  ZkPlugin* p = zk_plugin_create(ZK_PLUGIN_SYNTH, kRate);
  usePlugin(c, 0, p);
  for (int col = 0; col < 8; ++col) param(c, p, col * 5, 0);    // everything off...
  param(c, p, 2 * 5, 1);                                         // ...but the sine
  param(c, p, 2 * 5 + 1, 1);
  param(c, p, 2 * 5 + 3, 0);                                     // no FM
  send(c, cmd(ZK_CMD_NOTE_ON, 0, 57, 127));
  Buf b(kRate);
  render(c, b, 0, kRate);
  CHECK(std::abs(b.crossings(kRate / 4, kRate / 4 + kRate / 2) - 110) <= 1);
  zk_core_destroy(c);
  zk_plugin_destroy(p);
}

// Mono: a second key glides the one voice there, and letting go goes back to the first.
void synthMonoGoesBack() {
  zk::Synth s(kRate);
  for (int col = 0; col < 8; ++col) s.setParam(col * 5, 0);
  s.setParam(2 * 5, 1);
  s.setParam(2 * 5 + 1, 1);
  s.setParam(2 * 5 + 3, 0);
  s.setParam(ZK_SYNTH_MODE, 1);
  std::vector<float> l(kRate), r(kRate);
  auto pitchOver = [&](int frames) {
    std::fill(l.begin(), l.end(), 0.f);
    std::fill(r.begin(), r.end(), 0.f);
    for (int i = 0; i < frames; i += 512) s.render(&l[static_cast<std::size_t>(i)], &r[static_cast<std::size_t>(i)], std::min(512, frames - i));
    int n = 0;
    for (int i = frames / 2 + 1; i < frames; ++i) n += l[static_cast<std::size_t>(i - 1)] < 0.f && l[static_cast<std::size_t>(i)] >= 0.f;
    return n * 2.0 * kRate / frames;   // Hz over the second half
  };
  s.noteOn(57, 100, 1, false);
  CHECK(std::abs(pitchOver(kRate / 2) - 220) < 6);
  s.noteOn(69, 100, 2, false);
  CHECK(s.voicesSounding() == 1);
  CHECK(std::abs(pitchOver(kRate / 2) - 440) < 6);
  s.release(2);
  CHECK(std::abs(pitchOver(kRate / 2) - 220) < 6);
  s.release(1);
  pitchOver(kRate);
  CHECK(!s.active());
}

// Every pedal, on, with noise through it: finite, bounded, and (off again) gone quiet.
void everyPedal() {
  std::mt19937 rng(3);
  std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  for (int ped = 0; ped < 8; ++ped) {
    zk::TrackFx fx;
    fx.prepare(kRate);
    fx.setParam(ped * 5, 1);
    fx.setParam(ped * 5 + 1, 1);
    std::vector<float> l(512), r(512);
    float peak = 0.f;
    bool finite = true;
    for (int blk = 0; blk < 200; ++blk) {
      for (int i = 0; i < 512; ++i) l[static_cast<std::size_t>(i)] = r[static_cast<std::size_t>(i)] = blk < 100 ? u(rng) : 0.f;
      if (blk == 50) for (int k = 2; k < 5; ++k) fx.setParam(ped * 5 + k, 1.f);
      fx.process(l.data(), r.data(), 512, false);
      for (int i = 0; i < 512; ++i) {
        finite &= std::isfinite(l[static_cast<std::size_t>(i)]) && std::isfinite(r[static_cast<std::size_t>(i)]);
        peak = std::max({peak, std::fabs(l[static_cast<std::size_t>(i)]), std::fabs(r[static_cast<std::size_t>(i)])});
      }
    }
    CHECK(finite);
    CHECK(peak > 0.01f && peak < 16.f);   // the comp maxed out adds 45 dB to quiet noise, as in the browser
    if (!(peak > 0.01f && peak < 16.f)) std::fprintf(stderr, "  pedal %d peak %g\n", ped, static_cast<double>(peak));
    fx.setParam(ped * 5, 0);
    for (int blk = 0; blk < 40; ++blk) {
      std::fill(l.begin(), l.end(), 0.f);
      std::fill(r.begin(), r.end(), 0.f);
      fx.process(l.data(), r.data(), 512, false);
    }
    CHECK(!fx.anyOn());
    if (fx.anyOn()) std::fprintf(stderr, "  pedal %d still running\n", ped);
  }
}

// The ping-pong delay: an impulse comes back after one delay time (an 8th at 120 = 0.25s).
void delayTime() {
  zk::TrackFx fx;
  fx.prepare(kRate);
  fx.setTempo(120);
  fx.setParam(6 * 5, 1);
  fx.setParam(6 * 5 + 1, 1);       // all wet
  fx.setParam(6 * 5 + 2, 2.f / 7);
  std::vector<float> l(kRate), r(kRate);
  l[100] = r[100] = 1.f;
  for (int i = 0; i < kRate; i += 512) fx.process(&l[static_cast<std::size_t>(i)], &r[static_cast<std::size_t>(i)], std::min(512, kRate - i), true);
  int at = -1;
  for (int i = 200; i < kRate; ++i)
    if (std::fabs(l[static_cast<std::size_t>(i)]) > 0.05f) { at = i; break; }
  CHECK(std::abs(at - (100 + kRate / 4)) < 20);
}

// The reverb rings for about its decay time.
void reverbDecay() {
  zk::Reverb v;
  v.prepare(kRate);
  v.set(1.0, 0.5f, 0);
  std::vector<float> out(static_cast<std::size_t>(kRate * 2));
  for (int i = 0; i < kRate * 2; ++i) {
    float l, r;
    v.process(i == 0 ? 1.f : 0.f, l, r);
    out[static_cast<std::size_t>(i)] = l;
  }
  auto rms = [&](int from, int to) {
    double s = 0;
    for (int i = from; i < to; ++i) s += out[static_cast<std::size_t>(i)] * out[static_cast<std::size_t>(i)];
    return std::sqrt(s / (to - from));
  };
  const double early = rms(kRate / 10, kRate / 5), late = rms(kRate * 11 / 10, kRate * 6 / 5);
  const double dropDb = 20 * std::log10(early / late);
  CHECK(dropDb > 45 && dropDb < 80);                                      // ~60 dB over a second
}

void clockEventsAreRegular() {
  for (int block : {128, 37, 512, 4096}) {
    ZkCore* c = zk_core_create(kRate);
    Buf b(kRate);
    render(c, b, 0, kRate, block);
    std::vector<std::uint64_t> frames;
    for (ZkEvent e; zk_core_poll(c, &e);) {
      CHECK(e.type == ZK_EVT_CLOCK && e.dropped == 0);
      frames.push_back(e.frame);
    }
    CHECK(frames.size() == 100);
    bool regular = true;
    for (std::size_t i = 0; i < frames.size(); ++i) regular &= frames[i] == (i + 1) * 480;
    CHECK(regular);
    std::uint64_t f;
    double h;
    zk_core_clock(c, &f, &h);
    CHECK(f + static_cast<std::uint64_t>(std::min(block, kRate)) >= kRate && f < static_cast<std::uint64_t>(kRate));
    zk_core_destroy(c);
  }
}

void unpolledEventsAreCounted() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate * 20);
  render(c, b, 0, kRate * 20);
  int got = 0;
  for (ZkEvent e; zk_core_poll(c, &e);) ++got;
  CHECK(got == 1024);
  Buf more(480);
  render(c, more, 0, 480);
  ZkEvent e{};
  CHECK(zk_core_poll(c, &e) && e.dropped == 2000 - 1024);
  zk_core_destroy(c);
}

// Retiring a sample set stops it and gives it back.
void retireGivesBack() {
  ZkCore* c = zk_core_create(kRate);
  ZkSamples* s = sineSet(60);
  useSamples(c, 0, ZK_INST_SAMPLER, s);
  send(c, cmd(ZK_CMD_NOTE_ON, 0, 60, 100));
  send(c, playNote(0, 62, 100, 10000, 20000));
  Buf b(kRate);
  render(c, b, 0, 4800);
  ZkCommand r = cmd(ZK_CMD_RETIRE_SAMPLES);
  r.ptr = s;
  send(c, r);
  render(c, b, 4800, kRate - 4800);
  CHECK(b.peak(4800 + 4800) < 1e-4f);
  bool back = false;
  for (ZkEvent e; zk_core_poll(c, &e);) back |= e.type == ZK_EVT_RETIRED && e.ptr == s;
  CHECK(back);
  zk_core_destroy(c);
  zk_samples_destroy(s);
}

// UI and MIDI threads sending while the audio thread renders (run under ZK_TSAN to check races).
void manySendersWhileRendering() {
  ZkCore* c = zk_core_create(kRate);
  ZkPlugin* p = zk_plugin_create(ZK_PLUGIN_SYNTH, kRate);
  ZkSamples* s = sineSet(60, 0.5);
  usePlugin(c, 0, p);
  useSamples(c, 1, ZK_INST_SAMPLER, s);
  std::atomic<bool> stop{false};
  std::thread audio([&] {
    std::vector<float> l(256), r(256);
    double t = 0;
    while (!stop.load()) {
      zk_core_render(c, l.data(), r.data(), 256, t += 256.0 / kRate);
      drain(c);
      uint64_t f;
      double h;
      zk_core_clock(c, &f, &h);
    }
  });
  std::atomic<int> sent{0};
  std::vector<std::thread> senders;
  for (int t = 0; t < 4; ++t)
    senders.emplace_back([&, t] {
      for (int i = 0; i < 2000; ++i) {
        const int note = 40 + (t * 7 + i) % 40;
        sent += send(c, cmd(ZK_CMD_NOTE_ON, t % 2, note, 90));
        sent += send(c, cmd(ZK_CMD_NOTE_OFF, t % 2, note));
        uint64_t f;
        double h;
        zk_core_clock(c, &f, &h);
      }
    });
  for (auto& s2 : senders) s2.join();
  stop = true;
  audio.join();
  CHECK(sent.load() > 0);
  zk_core_destroy(c);
  zk_plugin_destroy(p);
  zk_samples_destroy(s);
}

// The input history: frames come back where they were written, stamped with their host times,
// and the first loud one is found.
void captureHistory() {
  ZkCapture* c = zk_capture_create(kRate, 1.0);   // a second's ring
  std::vector<float> l(480), r(480);
  for (int blk = 0; blk < 300; ++blk) {           // 3 seconds: wraps round three times
    for (int i = 0; i < 480; ++i) l[static_cast<std::size_t>(i)] = r[static_cast<std::size_t>(i)] = static_cast<float>(blk * 480 + i) * 1e-6f;
    if (blk == 250) l[100] = 0.9f;
    zk_capture_write(c, l.data(), r.data(), 480, 10.0 + blk * 0.01);
  }
  CHECK(zk_capture_written(c) == 300 * 480);
  CHECK(std::fabs(zk_capture_time_of(c, 250 * 480) - 12.5) < 1e-9);
  CHECK(zk_capture_frame_at(c, 12.5) == 250 * 480);
  std::vector<float> out(1000);
  CHECK(zk_capture_read(c, 299 * 480, 1000, out.data(), nullptr) == 480);   // only 480 there yet
  CHECK(std::fabs(out[10] - static_cast<float>(299 * 480 + 10) * 1e-6f) < 1e-9f);
  CHECK(zk_capture_read(c, 0, 10, out.data(), nullptr) == 0);              // long gone
  CHECK(zk_capture_find(c, 200 * 480, 0.5f) == 250 * 480 + 100);
  CHECK(zk_capture_find(c, 251 * 480, 0.5f) == -1);
  zk_capture_destroy(c);
}

}  // namespace

int main() {
  const std::vector<std::pair<const char*, std::function<void()>>> tests = {
      {"spsc order and full", spscOrderAndFull},
      {"spsc threaded", spscThreaded},
      {"create rejects bad rates", createRejectsBadRates},
      {"silent without notes", silentWithoutNotes},
      {"sampler re-pitches", samplerRepitches},
      {"scheduled notes are sample-accurate", scheduledNotesAreSampleAccurate},
      {"late notes play at once", lateNotesPlayAtOnce},
      {"cancel keeps live notes", cancelKeepsLiveNotes},
      {"note off releases to silence", noteOffReleasesToSilence},
      {"clicks and master controls", clicksAndMasterControls},
      {"synth modes and random settings", synthModesAndRandomSettings},
      {"synth voice limit", synthVoiceLimit},
      {"synth pitch", synthPitch},
      {"synth mono goes back", synthMonoGoesBack},
      {"every pedal", everyPedal},
      {"delay time", delayTime},
      {"reverb decay", reverbDecay},
      {"clock events are regular", clockEventsAreRegular},
      {"unpolled events are counted", unpolledEventsAreCounted},
      {"retire gives back", retireGivesBack},
      {"many senders while rendering", manySendersWhileRendering},
      {"capture history", captureHistory},
  };
  for (const auto& [name, fn] : tests) {
    const int before = failures;
    fn();
    std::printf("%s %s\n", failures == before ? "ok  " : "FAIL", name);
  }
  std::printf(failures ? "\n%d check(s) failed\n" : "\nall passed\n", failures);
  return failures ? 1 : 0;
}
