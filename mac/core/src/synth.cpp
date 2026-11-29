#include "synth.h"

#include <algorithm>
#include <cmath>

namespace zk {

namespace {

// The knobs' ranges, as synth.js has them.
double logMap(double lo, double hi, double v) { return lo * std::pow(hi / lo, v); }
double attackT(double v) { return logMap(0.001, 5, v); }
double decayT(double v) { return logMap(0.005, 8, v); }
double releaseT(double v) { return logMap(0.01, 10, v); }
double cutoffHz(double v) { return logMap(30, 18000, v); }
double colourHz(double v) { return logMap(200, 16000, v); }
double noiseDecayT(double v) { return logMap(0.01, 2, v); }
double glideT(double v) { return logMap(0.01, 1.5, v); }
int octaveOf(float v) { return static_cast<int>(std::lround(v * 4)) - 2; }
float centsOf(float v) { return (v - 0.5f) * 100.f; }
float dutyOf(float v) { return 0.5f - v * 0.45f; }
float fmIndex(float v) { return 8.f * v * v; }
float resDb(float v) { return -3.f + 24.f * std::pow(v, 1.5f); }
int stepIndex(int count, float v) { return std::clamp(static_cast<int>(std::lround(v * static_cast<float>(count - 1))), 0, count - 1); }

constexpr float kRatios[] = {0.5f, 1, 2, 3, 3.5f, 4, 5, 7};
constexpr double kLfoBeats[] = {0.125, 1.0 / 6, 0.25, 1.0 / 3, 0.5, 2.0 / 3, 1, 2, 4, 8};
constexpr float kLevel[] = {0.42f, 0.4f, 0.6f, 0.5f};   // saw, square, sine, noise
constexpr float kOut = 0.9f;                            // the synth's volume at 100%
constexpr int kControl = 16;                            // samples between filter and pitch updates
constexpr double kSmooth = 0.02;                        // a turned control glides this fast (tau)

// BASE in synth.js: where every column starts.
constexpr float kBase[8][5] = {
    {0, 0.8f, 0.5f, 0.5f, 0},       {0, 0.6f, 0.5f, 0.5f, 0},       {0, 0.7f, 0.5f, 0, 1.f / 7},
    {0, 0.3f, 0.6f, 1, 0},          {1, 0.55f, 0.2f, 0, 0.3f},      {1, 0.35f, 0, 0.45f, 0.3f},
    {1, 0, 0.5f, 0.8f, 0.35f},      {0, 0.2f, 3.f / 9, 0, 0},
};

}  // namespace

Synth::Synth(double sampleRate) : sr_(sampleRate) {
  for (int c = 0; c < kCols; ++c)
    for (int k = 0; k < 5; ++k) setParam(c * 5 + k, kBase[c][k]);
  params_[ZK_SYNTH_MODE] = 0;
  params_[ZK_SYNTH_GLIDE] = 0;
  params_[ZK_SYNTH_VELOCITY] = 0.6f;
  params_[ZK_SYNTH_VOLUME] = 0.7f;
  for (Smoothed* s : {&out_, &pitchLfo_, &filterLfo_, &ampLfo_, &tremBase_}) s->prepare(sr_, kSmooth);
  applyTrack();
  for (Smoothed* s : {&out_, &pitchLfo_, &filterLfo_, &ampLfo_, &tremBase_}) s->set(s->targetValue());
}

int Synth::mode() const { return std::clamp(static_cast<int>(std::lround(params_[ZK_SYNTH_MODE])), 0, 2); }

void Synth::setParam(int index, float value) {
  if (index < 0 || index >= ZK_SYNTH_PARAMS || !std::isfinite(value)) return;
  params_[index] = value;
  if (index < kCols * 5) {
    ColParams& c = cols_[static_cast<std::size_t>(index / 5)];
    const int k = index % 5;
    if (k == 0) c.on = value >= 0.5f;
    else if (k == 1) c.main = clamp01(value);
    else c.p[k - 2] = clamp01(value);
  }
  applyAll();
}

void Synth::applyAll() {
  applyTrack();
  for (Voice& v : voices_)
    if (v.on) apply(v, false);
}

void Synth::applyTrack() {
  const ColParams& l = cols_[Lfo];
  const int dest = stepIndex(3, l.p[2]);
  const float depth = l.on ? l.main : 0.f;
  out_.target(kOut * params_[ZK_SYNTH_VOLUME]);
  pitchLfo_.target(dest == 0 ? 1200.f * depth * depth * depth : 0.f);   // vibrato: fine at the bottom of the knob
  filterLfo_.target(dest == 1 ? 4800.f * depth : 0.f);
  ampLfo_.target(dest == 2 ? depth / 2 : 0.f);
  tremBase_.target(dest == 2 ? 1.f - depth / 2 : 1.f);
}

void Synth::envShapes(double& a, double& d, float& s, double& r, double& fa, double& fd, float& fs) const {
  const ColParams& amp = cols_[Amp];
  if (amp.on) { a = attackT(amp.main); d = decayT(amp.p[0]); s = amp.p[1]; r = releaseT(amp.p[2]); }
  else { a = 0.003; d = 1; s = 1; r = 0.03; }   // amp off: a plain gate
  const ColParams& f = cols_[FEnv];
  fa = attackT(f.p[0]);
  fd = decayT(f.p[1]);
  fs = f.p[2];
}

// Everything but the envelopes, from the settings: at once when the note starts, gliding when a
// control is turned.
void Synth::apply(Voice& v, bool first) {
  auto set = [first](Smoothed& s, float x) { if (first) s.set(x); else s.target(x); };
  auto lvl = [this](int c) { return (cols_[static_cast<std::size_t>(c)].on ? cols_[static_cast<std::size_t>(c)].main : 0.f) * kLevel[c]; };
  const ColParams &saw = cols_[Saw], &sq = cols_[Square], &sine = cols_[Sine], &noise = cols_[NoiseCol];
  set(v.sawLvl, lvl(Saw));
  set(v.sawSide, std::min(1.f, saw.p[2] * 6.f) * 0.75f);
  set(v.sawCents, static_cast<float>(octaveOf(saw.p[0]) * 1200) + centsOf(saw.p[1]));
  set(v.sawSpread, saw.p[2] * 35.f);
  set(v.sqLvl, lvl(Square));
  set(v.sqCents, static_cast<float>(octaveOf(sq.p[0]) * 1200) + centsOf(sq.p[1]));
  v.duty = std::round(dutyOf(sq.p[2]) * 100.f) / 100.f;
  set(v.sineLvl, lvl(Sine));
  set(v.sineCents, static_cast<float>(octaveOf(sine.p[0]) * 1200));
  set(v.fmAmt, fmIndex(sine.p[1]));
  set(v.modRatio, kRatios[stepIndex(8, sine.p[2])]);
  set(v.noiseLvl, lvl(NoiseCol));
  set(v.noiseHz, static_cast<float>(colourHz(noise.p[0])));
  set(v.noiseQ, resDb(noise.p[2] * 0.8f));

  // Filter: LP 24 is two lowpasses (the second resonant); the others use the first and leave the
  // second out. Off: both out.
  const ColParams& f = cols_[Filter];
  const int type = stepIndex(4, f.p[1]);
  const float res = f.p[0], key = f.p[2];
  static constexpr FilterType kT1[] = {FilterType::Lowpass, FilterType::Lowpass, FilterType::Bandpass, FilterType::Highpass};
  v.t1 = f.on ? kT1[type] : FilterType::Bypass;
  v.t2 = f.on && type == 0 ? FilterType::Lowpass : FilterType::Bypass;
  set(v.cutoff, f.on ? static_cast<float>(cutoffHz(f.main)) : 20000.f);
  set(v.keyCents, f.on ? key * static_cast<float>(v.note - 60) * 100.f : 0.f);
  set(v.q1, type == 0 ? -3.f : type == 2 ? 0.5f + 12.f * res * res : resDb(res));
  set(v.q2, resDb(res));
  const float vs = params_[ZK_SYNTH_VELOCITY];
  const float velScale = 1.f - vs + vs * (v.vel / 127.f);
  set(v.fenvAmt, f.on && cols_[FEnv].on ? cols_[FEnv].main * 7200.f * velScale : 0.f);
}

void Synth::startVoice(Voice& v, int note, float vel, std::uint32_t id, bool scheduled, int fromNote) {
  v = Voice{};
  v.on = true;
  v.note = note;
  v.vel = vel;
  v.id = id;
  v.scheduled = scheduled;
  v.age = ++clock_;
  v.amp.sr = v.fenv.sr = sr_;
  for (Smoothed* s : {&v.pitch, &v.sawLvl, &v.sawSide, &v.sawCents, &v.sawSpread, &v.sqLvl, &v.sqCents, &v.sineLvl, &v.sineCents,
                      &v.fmAmt, &v.modRatio, &v.noiseLvl, &v.noiseHz, &v.noiseQ, &v.cutoff, &v.keyCents, &v.q1, &v.q2, &v.fenvAmt})
    s->prepare(sr_, kSmooth);
  for (int c = 0; c < 4; ++c) v.has[c] = cols_[static_cast<std::size_t>(c)].on;
  v.noiseL.seed(static_cast<std::uint32_t>(v.age * 2654435761u));
  v.noiseR.seed(static_cast<std::uint32_t>(v.age * 2246822519u + 1));
  const ColParams& noise = cols_[NoiseCol];
  const float dv = noise.p[1];
  v.noiseEnv = 1.f;
  v.noiseCoef = dv < 0.98f ? static_cast<float>(1.0 - std::exp(-1.0 / (noiseDecayT(dv) / 3 * sr_))) : 0.f;
  v.pitch.set(fromNote >= 0 ? static_cast<float>((fromNote - note) * 100) : 0.f);
  apply(v, true);
  if (fromNote >= 0) glideTo(v, note);
  trigger(v, vel);
}

void Synth::trigger(Voice& v, float vel) {
  v.released = false;
  v.dying = false;
  v.endIn = -1;
  v.vel = vel;
  double a, d, r, fa, fd;
  float s, fs;
  envShapes(a, d, s, r, fa, fd, fs);
  const float vs = params_[ZK_SYNTH_VELOCITY];
  const float peak = 1.f - vs + vs * std::pow(vel / 127.f, 1.2f);
  v.amp.attack(peak, a, s * peak, d / 3);
  v.fenv.attack(1.f, fa, fs, fd / 3);
  apply(v, false);   // velocity sets the filter envelope's depth
}

// Mono: carry on holding (a newer note took over before this one was let go).
void Synth::hold(Voice& v) {
  v.released = false;
  v.dying = false;
  v.endIn = -1;
  double a, d, r, fa, fd;
  float s, fs;
  envShapes(a, d, s, r, fa, fd, fs);
  const float peak = v.amp.value > 0 ? v.amp.value : 1.f;
  v.amp.towards(std::max(s * peak, 0.0001f), d / 3);
  v.fenv.towards(fs, fd / 3);
}

void Synth::glideTo(Voice& v, int note) {
  const float g = params_[ZK_SYNTH_GLIDE], cents = static_cast<float>((note - v.note) * 100);
  if (g < 0.01f) v.pitch.set(cents);
  else v.pitch.target(cents, glideT(g) / 3);
}

void Synth::releaseVoice(Voice& v) {
  if (!v.on || v.dying) return;
  double a, d, r, fa, fd;
  float s, fs;
  envShapes(a, d, s, r, fa, fd, fs);
  v.released = true;
  v.amp.towards(0.f, r / 4);
  v.fenv.towards(0.f, r / 4);
  v.endIn = static_cast<std::int64_t>((r * 1.4 + 0.05) * sr_);
}

void Synth::killVoice(Voice& v) {
  if (!v.on || v.dying) return;
  v.dying = true;
  v.amp.towards(0.f, 0.008);
  v.endIn = static_cast<std::int64_t>(0.06 * sr_);
}

Synth::Voice* Synth::findVoice(std::uint32_t id) {
  for (Voice& v : voices_)
    if (v.on && v.id == id) return &v;
  return nullptr;
}

Synth::Voice& Synth::freeVoice() {
  for (Voice& v : voices_)
    if (!v.on) return v;
  Voice* oldest = &voices_[0];
  for (Voice& v : voices_)
    if (v.age < oldest->age) oldest = &v;
  if (oldest == mono_) mono_ = nullptr;
  return *oldest;
}

void Synth::noteOn(int note, float velocity, std::uint32_t id, bool scheduled) {
  if (mode() == 0) {
    if (mono_) { killVoice(*mono_); mono_ = nullptr; heldCount_ = 0; hasCurrent_ = false; }
    int sounding = 0;
    Voice* oldest = nullptr;
    for (Voice& v : voices_) {
      if (!v.on || v.dying) continue;
      ++sounding;
      if (!oldest || v.age < oldest->age) oldest = &v;
    }
    if (sounding >= kVoices && oldest) killVoice(*oldest);
    startVoice(freeVoice(), note, velocity, id, scheduled, -1);
    return;
  }
  // Mono and legato: one voice. A new note takes it over (gliding there if Glide is up); in
  // legato, a note played while another is held doesn't restart the envelopes.
  const bool overlap = hasCurrent_;
  if (mono_ && mono_->on && !mono_->dying) {
    glideTo(*mono_, note);
    if (mode() == 2 && overlap) hold(*mono_);
    else trigger(*mono_, velocity);
    mono_->scheduled = scheduled;
  } else {
    for (Voice& v : voices_) killVoice(v);              // poly notes from before a switch
    Voice& v = freeVoice();
    startVoice(v, note, velocity, id, scheduled, params_[ZK_SYNTH_GLIDE] >= 0.01f ? lastNote_ : -1);
    mono_ = &v;
  }
  if (heldCount_ == static_cast<int>(held_.size())) {     // forget the oldest
    std::move(held_.begin() + 1, held_.end(), held_.begin());
    --heldCount_;
  }
  held_[static_cast<std::size_t>(heldCount_++)] = Held{note, velocity, id, scheduled};
  currentId_ = id;
  hasCurrent_ = true;
  lastNote_ = note;
}

void Synth::release(std::uint32_t id) {
  if (Voice* v = findVoice(id); v && v != mono_) { releaseVoice(*v); return; }
  int at = -1;
  for (int i = 0; i < heldCount_; ++i)
    if (held_[static_cast<std::size_t>(i)].id == id) at = i;
  if (at < 0) return;
  std::move(held_.begin() + at + 1, held_.begin() + heldCount_, held_.begin() + at);
  --heldCount_;
  if (!hasCurrent_ || id != currentId_) return;            // a newer note has the voice
  if (heldCount_ > 0 && mono_) {                           // an older note is still down: back to it
    const Held& back = held_[static_cast<std::size_t>(heldCount_ - 1)];
    currentId_ = back.id;
    glideTo(*mono_, back.note);
    hold(*mono_);
    return;
  }
  hasCurrent_ = false;
  if (mono_) releaseVoice(*mono_);
}

void Synth::kill(bool scheduledOnly) {
  for (Voice& v : voices_)
    if (v.on && (!scheduledOnly || v.scheduled)) killVoice(v);
  if (mono_ && mono_->dying) {
    heldCount_ = 0;
    hasCurrent_ = false;
  }
}

bool Synth::active() const {
  for (const Voice& v : voices_)
    if (v.on) return true;
  return false;
}

int Synth::voicesSounding() const {
  int n = 0;
  for (const Voice& v : voices_) n += v.on && !v.dying;
  return n;
}

bool Synth::renderVoice(Voice& v, float* left, float* right, int frames, const float* lfo) {
  const bool stereo = v.has[NoiseCol];
  const double base = noteHz(v.note);
  for (int i0 = 0; i0 < frames; i0 += kControl) {
    const int n = std::min(kControl, frames - i0);
    const float l0 = lfo[i0];
    const float pitchC = v.pitch.advance(n) + pitchLfo_.value() * l0;
    const double pitchRatio = centsToRatio(pitchC);
    // Oscillator increments for this stretch.
    const float spread = v.sawSpread.advance(n);
    const double sawHz = base * centsToRatio(v.sawCents.advance(n) + pitchC);
    const double sawInc[3] = {sawHz / sr_, sawHz * centsToRatio(-spread) / sr_, sawHz * centsToRatio(spread) / sr_};
    const double sqInc = base * centsToRatio(v.sqCents.advance(n) + pitchC) / sr_;
    const double sineHz = base * centsToRatio(v.sineCents.advance(n));
    const double modHz = sineHz * v.modRatio.advance(n);
    const double fmHz = v.fmAmt.advance(n) * modHz;
    const double modInc = modHz * pitchRatio / sr_;
    const float sawLvl = v.sawLvl.advance(n), side = v.sawSide.advance(n), sqLvl = v.sqLvl.advance(n);
    const float sineLvl = v.sineLvl.advance(n), noiseLvl = v.noiseLvl.advance(n);
    // Filters.
    const double fc = v.cutoff.advance(n) * centsToRatio(v.keyCents.advance(n) + v.fenvAmt.advance(n) * v.fenv.value + filterLfo_.value() * l0);
    v.f1.set(v.t1, sr_, fc, v.q1.advance(n));
    v.f2.set(v.t2, sr_, fc, v.q2.advance(n));
    if (v.has[NoiseCol]) v.nf.set(FilterType::Lowpass, sr_, v.noiseHz.advance(n), v.noiseQ.advance(n));

    for (int i = i0; i < i0 + n; ++i) {
      float m = 0.f;
      if (v.has[Saw]) {
        const float s0 = sawAt(v.sawPh[0], sawInc[0]), s1 = sawAt(v.sawPh[1], sawInc[1]), s2 = sawAt(v.sawPh[2], sawInc[2]);
        m += (s0 + (s1 + s2) * side) * sawLvl;
        for (int k = 0; k < 3; ++k) advancePhase(v.sawPh[k], sawInc[k]);
      }
      if (v.has[Square]) {
        m += pulseAt(v.sqPh, sqInc, v.duty) * sqLvl;
        advancePhase(v.sqPh, sqInc);
      }
      if (v.has[Sine]) {
        const float mod = sineAt(v.modPh);
        advancePhase(v.modPh, modInc);
        m += sineAt(v.carPh) * sineLvl;
        advancePhase(v.carPh, (sineHz + fmHz * mod) * pitchRatio / sr_);
      }
      float xl = m, xr = m;
      if (v.has[NoiseCol]) {
        const float g = noiseLvl * v.noiseEnv;
        xl += v.nf.process(v.nfL, v.noiseL.next()) * g;
        xr += v.nf.process(v.nfR, v.noiseR.next()) * g;
        v.noiseEnv -= v.noiseEnv * v.noiseCoef;
      }
      const float amp = v.amp.next();
      v.fenv.next();
      if (v.t1 != FilterType::Bypass) { xl = v.f1.process(v.f1L, xl); if (stereo) xr = v.f1.process(v.f1R, xr); }
      if (v.t2 != FilterType::Bypass) { xl = v.f2.process(v.f2L, xl); if (stereo) xr = v.f2.process(v.f2R, xr); }
      left[i] += xl * amp;
      right[i] += (stereo ? xr : xl) * amp;
      if (v.endIn >= 0 && --v.endIn <= 0) {
        if (&v == mono_) { mono_ = nullptr; heldCount_ = 0; hasCurrent_ = false; }
        v.on = false;
        return stereo;
      }
    }
  }
  return stereo;
}

bool Synth::render(float* left, float* right, int frames) {
  frames = std::min(frames, 512);
  // The LFO, shared: free-running, its rate a division of the tempo.
  const ColParams& l = cols_[Lfo];
  const double hz = bpm_ / 60.0 / kLfoBeats[stepIndex(10, l.p[0])];
  const int shape = stepIndex(4, l.p[1]);
  for (int i = 0; i < frames; ++i) {
    lfoBuf_[i] = lfoShape(shape, lfoPh_);
    advancePhase(lfoPh_, hz / sr_);
  }
  if (!active()) {
    for (Smoothed* s : {&out_, &pitchLfo_, &filterLfo_, &ampLfo_, &tremBase_}) s->set(s->targetValue());
    return false;
  }
  float vl[512] = {}, vr[512] = {};
  bool stereo = false;
  for (Voice& v : voices_)
    if (v.on) stereo |= renderVoice(v, vl, vr, frames, lfoBuf_);
  for (int i = 0; i < frames; ++i) {
    pitchLfo_.next();
    filterLfo_.next();
    const float g = out_.next() * (tremBase_.next() + ampLfo_.next() * lfoBuf_[i]);
    left[i] += vl[i] * g;
    right[i] += vr[i] * g;
  }
  return stereo;
}

}  // namespace zk
