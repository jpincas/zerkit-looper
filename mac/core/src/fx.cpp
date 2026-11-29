#include "fx.h"

#include <algorithm>
#include <cmath>

namespace zk {

namespace {

double logMap(double lo, double hi, double v) { return lo * std::pow(hi / lo, v); }
double decaySecs(double v) { return logMap(0.2, 10, v); }
double lfoHz(double v) { return logMap(0.05, 8, v); }
double fxCutoffHz(double v) { return logMap(80, 18000, v); }
double delayToneHz(double v) { return logMap(600, 14000, v); }
int stepIndex(int count, float v) { return std::clamp(static_cast<int>(std::lround(v * static_cast<float>(count - 1))), 0, count - 1); }

constexpr double kDivisions[] = {0.25, 1.0 / 3, 0.5, 0.75, 2.0 / 3, 1, 1.5, 2};               // delay times, in beats
constexpr double kRates[] = {0.125, 1.0 / 6, 0.25, 1.0 / 3, 0.5, 0.75, 2.0 / 3, 1, 2, 4};       // tremolo rates
constexpr double kRamp = 0.03;
constexpr int kControl = 16;

// The defaults (fx.js DEFAULTS): mix, then the three controls.
constexpr float kDefaults[8][4] = {
    {1, 0.4f, 0.3f, 0.3f}, {1, 0.4f, 0.6f, 0.6f}, {1, 0.6f, 0.2f, 0}, {0.5f, 0.3f, 0.5f, 0.1f},
    {0.5f, 0.3f, 0.7f, 0.4f}, {1, 5.f / 9, 0.5f, 0}, {0.3f, 2.f / 7, 0.3f, 0.6f}, {0.3f, 0.4f, 0.6f, 0.1f},
};

// A Schroeder allpass on a delay line (the reverb's input diffusion).
float allpass(DelayLine& d, float len, float x, float g) {
  const float delayed = d.read(len);
  const float v = x + g * delayed;
  d.write(v);
  return delayed - g * v;
}

}  // namespace

// ---- reverb ----------------------------------------------------------------------------------------

void Reverb::prepare(double sampleRate) {
  sr_ = sampleRate;
  const double s = sampleRate / 1000.0;
  pre_.allocate(static_cast<int>(0.5 * sampleRate) + 8);
  constexpr double kDiff[] = {4.77, 3.59, 12.73, 9.31};
  for (int i = 0; i < 4; ++i) {
    diffLen_[static_cast<std::size_t>(i)] = static_cast<float>(kDiff[i] * s);
    diff_[static_cast<std::size_t>(i)].allocate(static_cast<int>(kDiff[i] * s) + 8);
  }
  constexpr double kLen[kLines] = {29.7, 37.1, 41.1, 43.7, 53.3, 59.9, 67.7, 73.1};
  for (int i = 0; i < kLines; ++i) {
    len_[static_cast<std::size_t>(i)] = static_cast<float>(kLen[i] * s);
    lines_[static_cast<std::size_t>(i)].allocate(static_cast<int>(kLen[i] * s) + 8);
  }
  decay_ = tone_ = -1;
  set(2, 0.5f, 0);
}

void Reverb::set(double decaySeconds, float tone, double predelaySeconds) {
  predelay_ = static_cast<float>(std::max(1.0, predelaySeconds * sr_));
  if (decaySeconds == decay_ && tone == tone_) return;
  decay_ = decaySeconds;
  tone_ = tone;
  for (int i = 0; i < kLines; ++i)                   // each line loses 60 dB over the decay time
    gain_[static_cast<std::size_t>(i)] = static_cast<float>(std::pow(10.0, -3.0 * len_[static_cast<std::size_t>(i)] / (decaySeconds * sr_)));
  dampCoef_ = 0.25f + 0.7f * tone;                   // in the loop: darker every time round
  // As loud as the browser's normalised convolution (Chromium scales its impulse to unit power,
  // then by -58 dB and 44.1k / rate: noise comes out sqrt(decay x rate) x that), from the network's
  // own gain, measured at 48k for a spread of decays and tones.
  static constexpr double kT[] = {0.2, 0.35, 0.6, 1.0, 1.7, 3.0, 5.5, 10.0};
  static constexpr double kRaw[8][5] = {
      {0.1689, 0.2152, 0.2512, 0.2822, 0.3091}, {0.3225, 0.4155, 0.4861, 0.5480, 0.6038}, {0.4986, 0.6453, 0.7622, 0.8616, 0.9538},
      {0.6718, 0.8791, 1.0487, 1.1926, 1.3296}, {0.8628, 1.1316, 1.3576, 1.5664, 1.7698}, {1.0696, 1.4175, 1.7158, 1.9847, 2.2689},
      {1.3058, 1.7476, 2.1426, 2.5154, 2.8866}, {1.5638, 2.0896, 2.5897, 3.0413, 3.5609}};
  const double t = std::clamp(decaySeconds, kT[0], kT[7]);
  int i = 0;
  while (i < 6 && t > kT[i + 1]) ++i;
  const double ft = std::log(t / kT[i]) / std::log(kT[i + 1] / kT[i]);
  const double tn = std::clamp(static_cast<double>(tone), 0.0, 1.0) * 4;
  const int j = std::min(3, static_cast<int>(tn));
  const double fn = tn - j;
  auto at = [&](int a, int b) { return kRaw[a][b] + (kRaw[a][b + 1] - kRaw[a][b]) * fn; };
  const double raw = at(i, j) + (at(i + 1, j) - at(i, j)) * ft;
  const double target = std::sqrt(decaySeconds * sr_) * std::pow(10.0, -58.0 / 20.0) * 44100.0 / sr_;
  scale_ = static_cast<float>(target / raw);
}

void Reverb::reset() {
  pre_.clear();
  for (auto& d : diff_) d.clear();
  for (auto& l : lines_) l.clear();
  damp_.fill(0.f);
}

void Reverb::process(float in, float& l, float& r) {
  float x = pre_.read(predelay_);
  pre_.write(in);
  for (int i = 0; i < 4; ++i) x = allpass(diff_[static_cast<std::size_t>(i)], diffLen_[static_cast<std::size_t>(i)], x, i < 2 ? 0.75f : 0.625f);
  float o[kLines], sum = 0.f;
  for (int i = 0; i < kLines; ++i) {
    const auto k = static_cast<std::size_t>(i);
    const float y = lines_[k].read(len_[k]);
    damp_[k] += dampCoef_ * (y - damp_[k]);
    o[i] = damp_[k] * gain_[k];
    sum += o[i];
  }
  const float h = 2.f / kLines * sum;
  float outL = 0.f, outR = 0.f;
  for (int i = 0; i < kLines; ++i) {
    lines_[static_cast<std::size_t>(i)].write(o[i] - h + (i & 1 ? -x : x));
    outL += (i < 4 ? o[i] : -o[i] * 0.5f) * ((i & 1) ? -1.f : 1.f);
    outR += (i >= 4 ? o[i] : -o[i] * 0.5f) * ((i & 2) ? -1.f : 1.f);
  }
  l = outL * scale_;
  r = outR * scale_;
}

// ---- the pedalboard -------------------------------------------------------------------------------

void TrackFx::prepare(double sampleRate) {
  sr_ = sampleRate;
  for (int i = 0; i < kPedals; ++i) {
    PedalState& p = ped_[static_cast<std::size_t>(i)];
    p.mix = kDefaults[i][0];
    for (int k = 0; k < 3; ++k) p.p[k] = kDefaults[i][k + 1];
    p.dry.prepare(sr_, kRamp);
    p.wet.prepare(sr_, kRamp);
    p.dry.set(1.f);
    p.wet.set(0.f);
  }
  comp_.prepare(sr_);
  for (Smoothed* s : {&compMakeup_, &drivePre_, &driveLevel_, &driveTone_, &filtHz_, &filtQ_, &filtDepth_, &chorusRate_, &chorusAmt_,
                      &chorusFb_, &phRate_, &phAmt_, &phFb_, &tremAmt_, &tremBase_, &delaySecs_, &delayHz_, &delayFb_, &verbPre_})
    s->prepare(sr_, kRamp);
  for (auto& d : chorusD_) d.allocate(static_cast<int>(0.06 * sr_));
  phLoopL_.allocate(static_cast<int>(0.002 * sr_) + 4);
  phLoopR_.allocate(static_cast<int>(0.002 * sr_) + 4);
  dl_.allocate(static_cast<int>(4.1 * sr_));
  dr_.allocate(static_cast<int>(4.1 * sr_));
  verb_.prepare(sr_);
  dirty_ = true;
}

void TrackFx::setParam(int index, float value) {
  if (!std::isfinite(value)) return;
  if (index == kPedals * 5) { boardOn_ = value >= 0.5f; dirty_ = true; return; }
  if (index < 0 || index >= kPedals * 5) return;
  PedalState& p = ped_[static_cast<std::size_t>(index / 5)];
  const int k = index % 5;
  if (k == 0) p.on = value >= 0.5f;
  else if (k == 1) p.mix = clamp01(value);
  else p.p[k - 2] = clamp01(value);
  dirty_ = true;
}

bool TrackFx::anyOn() const {
  for (const PedalState& p : ped_)
    if (p.running) return true;
  return false;
}

void TrackFx::apply() {
  dirty_ = false;
  for (int i = 0; i < kPedals; ++i) {
    PedalState& st = ped_[static_cast<std::size_t>(i)];
    const bool on = boardOn_ && st.on;
    if (on && !st.running) { resetPedal(i); st.running = true; }
    const double m = st.mix;
    st.dry.target(on ? static_cast<float>(std::cos(m * kPi / 2)) : 1.f);
    st.wet.target(on ? static_cast<float>(std::sin(m * kPi / 2)) : 0.f);
    const float* p = st.p;
    switch (i) {
      case Comp:
        comp_.set(-50.f * p[0], 1.f + 19.f * p[1] * p[1], 6.f, 0.005, 0.15);
        compMakeup_.target(dbToGain(18.f * p[2]));
        break;
      case Drive: {
        drivePre_.target(1.f + p[0] * 3.f);
        driveTone_.target(static_cast<float>(logMap(800, 12000, p[1])));
        driveLevel_.target(0.15f + p[2] * 0.9f);
        driveK_ = 1.f + p[0] * 60.f;
        driveNorm_ = 1.f / std::tanh(driveK_);
        break;
      }
      case Filter:
        filtHz_.target(static_cast<float>(fxCutoffHz(p[0])));
        filtQ_.target(0.5f + 19.f * p[1] * p[1]);
        filtDepth_.target(p[2] * 3600.f);                      // up to 3 octaves either way
        break;
      case Chorus:
        chorusRate_.target(static_cast<float>(lfoHz(p[0] * 0.75)));
        chorusAmt_.target(0.0005f + p[1] * 0.007f);
        chorusFb_.target(p[2] * 0.35f);
        break;
      case Phaser:
        phRate_.target(static_cast<float>(lfoHz(p[0] * 0.75)));
        phAmt_.target(300.f + p[1] * 2400.f);
        phFb_.target(p[2] * 0.7f);
        break;
      case Trem:
        tremAmt_.target(p[1] * 0.5f);
        tremBase_.target(1.f - p[1] * 0.5f);
        break;
      case Delay:
        delaySecs_.target(static_cast<float>(std::min(4.0, kDivisions[stepIndex(8, p[0])] * 60.0 / bpm_)));
        delayHz_.target(static_cast<float>(delayToneHz(p[2])));
        delayFb_.target(p[1] * 0.92f);
        break;
      case Verb:
        verbPre_.target(p[2] * 0.15f);
        verb_.set(decaySecs(p[0]), p[1], verbPre_.value());
        break;
    }
  }
}

void TrackFx::resetPedal(int i) {
  switch (i) {
    case Comp: comp_.reset(); compMakeup_.set(compMakeup_.targetValue()); break;
    case Drive: driveL_.reset(); driveR_.reset(); driveTL_.reset(); driveTR_.reset(); break;
    case Filter: filtL_.reset(); filtR_.reset(); break;
    case Chorus: chorusD_[0].clear(); chorusD_[1].clear(); chorusLast_[0] = chorusLast_[1] = 0; break;
    case Phaser: for (int k = 0; k < 4; ++k) { phL_[k].reset(); phR_[k].reset(); } phLoopL_.clear(); phLoopR_.clear(); break;
    case Delay: dl_.clear(); dr_.clear(); tlS_.reset(); trS_.reset(); delaySecs_.set(delaySecs_.targetValue()); break;
    case Verb: verb_.reset(); break;
    default: break;
  }
}

// The pedal's own sound (its wet signal) for `frames` of input, into wl / wr.
void TrackFx::runPedal(int i, float* l, float* r, int frames, float* wl, float* wr) {
  const PedalState& st = ped_[static_cast<std::size_t>(i)];
  switch (i) {
    case Comp:
      for (int n = 0; n < frames; ++n) {
        float a = l[n], b = r[n];
        comp_.process(a, b);
        const float g = compMakeup_.next();
        wl[n] = a * g;
        wr[n] = b * g;
      }
      break;
    case Drive:
      for (int n0 = 0; n0 < frames; n0 += kControl) {
        const int m = std::min(kControl, frames - n0);
        driveTone_c_.set(FilterType::Lowpass, sr_, driveTone_.advance(m), 0.4);
        for (int n = n0; n < n0 + m; ++n) {
          const float pre = drivePre_.next(), lvl = driveLevel_.next();
          const float a = driveL_.process(driveK_ * std::clamp(l[n] * pre, -1.f, 1.f)) * driveNorm_;
          const float b = driveR_.process(driveK_ * std::clamp(r[n] * pre, -1.f, 1.f)) * driveNorm_;
          wl[n] = driveTone_c_.process(driveTL_, a) * lvl;
          wr[n] = driveTone_c_.process(driveTR_, b) * lvl;
        }
      }
      break;
    case Filter: {
      const double hz = bpm_ / 60.0 / 2.0;                         // a sweep every half note
      for (int n0 = 0; n0 < frames; n0 += kControl) {
        const int m = std::min(kControl, frames - n0);
        const double cents = sineAt(filtPh_) * filtDepth_.advance(m);
        filt_c_.set(FilterType::Lowpass, sr_, filtHz_.advance(m) * centsToRatio(cents), filtQ_.advance(m));
        advancePhase(filtPh_, hz * m / sr_);
        for (int n = n0; n < n0 + m; ++n) {
          wl[n] = filt_c_.process(filtL_, l[n]);
          wr[n] = filt_c_.process(filtR_, r[n]);
        }
      }
      break;
    }
    case Chorus:
      // Two short modulated delays, one per side, on the mono sum; the second LFO started 0.25s later.
      for (int n = 0; n < frames; ++n) {
        const float rate = chorusRate_.next(), amt = chorusAmt_.next(), fb = chorusFb_.next();
        const float in = 0.5f * (l[n] + r[n]) + (chorusLast_[0] + chorusLast_[1]) * fb;
        double ph2 = chorusPh_ - 0.25 * rate;
        ph2 -= std::floor(ph2);
        const float t0 = (0.015f + sineAt(chorusPh_) * amt) * static_cast<float>(sr_);
        const float t1 = (0.015f + sineAt(ph2) * amt) * static_cast<float>(sr_);
        const float a = chorusD_[0].read(t0), b = chorusD_[1].read(t1);
        chorusD_[0].write(in);
        chorusD_[1].write(in);
        chorusLast_[0] = a;
        chorusLast_[1] = b;
        wl[n] = a;
        wr[n] = b;
        advancePhase(chorusPh_, rate / sr_);
      }
      break;
    case Phaser: {
      for (int n0 = 0; n0 < frames; n0 += kControl) {
        const int m = std::min(kControl, frames - n0);
        const float rate = phRate_.advance(m);
        ph_c_.set(FilterType::Allpass, sr_, 800.0 * centsToRatio(sineAt(phPh_) * phAmt_.advance(m)), 0.7);
        advancePhase(phPh_, static_cast<double>(rate) * m / sr_);
        const float fb = phFb_.advance(m);
        const float loop = static_cast<float>(0.001 * sr_);
        for (int n = n0; n < n0 + m; ++n) {
          float a = l[n] + phLoopL_.read(loop) * fb, b = r[n] + phLoopR_.read(loop) * fb;
          for (int k = 0; k < 4; ++k) { a = ph_c_.process(phL_[k], a); b = ph_c_.process(phR_[k], b); }
          phLoopL_.write(a);
          phLoopR_.write(b);
          wl[n] = a;
          wr[n] = b;
        }
      }
      break;
    }
    case Trem: {
      const bool square = st.p[2] >= 0.5f;
      const double hz = bpm_ / 60.0 / kRates[stepIndex(10, st.p[0])];
      for (int n = 0; n < frames; ++n) {
        const float lfo = square ? (tremPh_ < 0.5 ? 1.f : -1.f) : sineAt(tremPh_);
        const float g = tremBase_.next() + tremAmt_.next() * lfo;
        advancePhase(tremPh_, hz / sr_);
        wl[n] = l[n] * g;
        wr[n] = r[n] * g;
      }
      break;
    }
    case Delay:
      // Ping-pong: left and right delays feeding each other through a lowpass.
      for (int n0 = 0; n0 < frames; n0 += kControl) {
        const int m = std::min(kControl, frames - n0);
        tone_c_.set(FilterType::Lowpass, sr_, delayHz_.advance(m), 0.5);
        for (int n = n0; n < n0 + m; ++n) {
          const float d = delaySecs_.next() * static_cast<float>(sr_), fb = delayFb_.next();
          const float tl = tone_c_.process(tlS_, dl_.read(d)), tr = tone_c_.process(trS_, dr_.read(d));
          dl_.write(0.5f * (l[n] + r[n]) + tr * fb);
          dr_.write(tl * fb);
          wl[n] = tl * 1.4f;
          wr[n] = tr * 1.4f;
        }
      }
      break;
    case Verb:
      for (int n = 0; n < frames; ++n) {
        if ((n & (kControl - 1)) == 0) verb_.set(decaySecs(st.p[0]), st.p[1], verbPre_.advance(kControl));
        verb_.process(0.5f * (l[n] + r[n]), wl[n], wr[n]);
      }
      break;
  }
}

bool TrackFx::process(float* left, float* right, int frames, bool stereo) {
  if (dirty_) apply();
  float wl[512], wr[512];
  frames = std::min(frames, 512);
  for (int i = 0; i < kPedals; ++i) {
    PedalState& st = ped_[static_cast<std::size_t>(i)];
    if (!st.running) continue;
    const bool on = boardOn_ && st.on;
    if (!on && st.wet.value() < 1e-4f && st.wet.targetValue() == 0.f) {   // off, and its sound has gone
      st.running = false;
      st.dry.set(1.f);
      st.wet.set(0.f);
      continue;
    }
    runPedal(i, left, right, frames, wl, wr);
    for (int n = 0; n < frames; ++n) {
      const float d = st.dry.next(), w = st.wet.next();
      left[n] = left[n] * d + wl[n] * w;
      right[n] = right[n] * d + wr[n] * w;
    }
    if (i == Chorus || i == Delay || i == Verb) stereo = true;
  }
  return stereo;
}

}  // namespace zk
