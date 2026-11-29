// DSP building blocks, matching the Web Audio nodes the browser version was made of, so the
// sounds port over: biquads with Web Audio's coefficient formulas, parameter smoothing like
// setTargetAtTime, band-limited oscillators, the stereo panner's law.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace zk {

inline constexpr double kPi = 3.14159265358979323846;
inline constexpr double kTwoPi = 2.0 * kPi;

inline float dbToGain(float db) { return std::pow(10.f, db / 20.f); }
inline float gainToDb(float g) { return 20.f * std::log10(std::max(g, 1e-9f)); }
inline double centsToRatio(double cents) { return std::exp2(cents / 1200.0); }
inline double noteHz(double note) { return 440.0 * std::exp2((note - 69.0) / 12.0); }
inline float clamp01(float v) { return std::clamp(v, 0.f, 1.f); }

// ---- smoothing: setTargetAtTime -----------------------------------------------------------------

// A value that glides exponentially towards its target with time constant tau (seconds), like
// AudioParam.setTargetAtTime. set() jumps.
class Smoothed {
 public:
  void prepare(double sampleRate, double tau) {
    sampleRate_ = sampleRate;
    setTau(tau);
  }
  void setTau(double tau) {
    tau_ = tau;
    coef_ = tau <= 0 ? 1.f : static_cast<float>(1.0 - std::exp(-1.0 / (tau * sampleRate_)));
  }
  void set(float v) { value_ = target_ = v; }
  void target(float v) { target_ = v; }
  void target(float v, double tau) { if (tau != tau_) setTau(tau); target_ = v; }
  float next() {
    value_ += (target_ - value_) * coef_;
    return value_;
  }
  // Advance n samples at once (for control-rate use).
  float advance(int n) {
    if (value_ == target_) return value_;
    const float k = static_cast<float>(1.0 - std::pow(1.0 - coef_, n));
    value_ += (target_ - value_) * k;
    if (std::fabs(target_ - value_) < 1e-7f) value_ = target_;
    return value_;
  }
  float value() const { return value_; }
  float targetValue() const { return target_; }
  bool settled() const { return std::fabs(target_ - value_) < 1e-6f; }

 private:
  double sampleRate_ = 48000.0, tau_ = 0.0;
  float coef_ = 1.f, value_ = 0.f, target_ = 0.f;
};

// ---- biquad: the Web Audio BiquadFilterNode ------------------------------------------------------

enum class FilterType : std::uint8_t { Lowpass, Highpass, Bandpass, Allpass, Bypass };

// One channel's state.
struct BiquadState {
  float z1 = 0.f, z2 = 0.f;
  void reset() { z1 = z2 = 0.f; }
};

struct BiquadCoefs {
  float b0 = 1.f, b1 = 0.f, b2 = 0.f, a1 = 0.f, a2 = 0.f;

  // Web Audio's formulas (the Audio EQ Cookbook). For lowpass and highpass, q is in dB (as
  // Web Audio has it); for bandpass and allpass it's the plain Q.
  void set(FilterType type, double sampleRate, double hz, double q) {
    const double nyquist = sampleRate / 2;
    hz = std::clamp(hz, 1.0, nyquist * 0.999);
    const double w0 = kTwoPi * hz / sampleRate, cw = std::cos(w0), sw = std::sin(w0);
    double nb0 = 1, nb1 = 0, nb2 = 0, a0 = 1, na1 = 0, na2 = 0;
    switch (type) {
      case FilterType::Lowpass: {
        const double alpha = sw / (2.0 * std::pow(10.0, q / 20.0));
        nb0 = (1 - cw) / 2; nb1 = 1 - cw; nb2 = (1 - cw) / 2;
        a0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha;
        break;
      }
      case FilterType::Highpass: {
        const double alpha = sw / (2.0 * std::pow(10.0, q / 20.0));
        nb0 = (1 + cw) / 2; nb1 = -(1 + cw); nb2 = (1 + cw) / 2;
        a0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha;
        break;
      }
      case FilterType::Bandpass: {
        const double alpha = sw / (2.0 * std::max(q, 1e-4));
        nb0 = alpha; nb1 = 0; nb2 = -alpha;
        a0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha;
        break;
      }
      case FilterType::Allpass: {
        const double alpha = sw / (2.0 * std::max(q, 1e-4));
        nb0 = 1 - alpha; nb1 = -2 * cw; nb2 = 1 + alpha;
        a0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha;
        break;
      }
      case FilterType::Bypass:
        break;
    }
    b0 = static_cast<float>(nb0 / a0);
    b1 = static_cast<float>(nb1 / a0);
    b2 = static_cast<float>(nb2 / a0);
    a1 = static_cast<float>(na1 / a0);
    a2 = static_cast<float>(na2 / a0);
  }

  // Transposed direct form II.
  float process(BiquadState& s, float x) const {
    const float y = b0 * x + s.z1;
    s.z1 = b1 * x - a1 * y + s.z2;
    s.z2 = b2 * x - a2 * y;
    return y;
  }
};

// ---- oscillators ----------------------------------------------------------------------------------

// PolyBLEP: smooths a waveform's jumps, so saws and pulses don't alias.
inline float polyBlep(double t, double dt) {
  if (t < dt) { t /= dt; return static_cast<float>(t + t - t * t - 1.0); }
  if (t > 1.0 - dt) { t = (t - 1.0) / dt; return static_cast<float>(t * t + t + t + 1.0); }
  return 0.f;
}

// Phase in [0, 1).
inline float sawAt(double phase, double dt) { return static_cast<float>(2.0 * phase - 1.0) - polyBlep(phase, dt); }

// A pulse of the given duty, DC removed and peak-normalised (as Web Audio normalises a PeriodicWave).
inline float pulseAt(double phase, double dt, double duty) {
  double p2 = phase + (1.0 - duty);
  if (p2 >= 1.0) p2 -= 1.0;
  // saw(phase) - saw(phase shifted by duty) = a pulse without DC.
  const float v = sawAt(phase, dt) - sawAt(p2, dt);
  return v / static_cast<float>(2.0 - 2.0 * std::min(duty, 0.5));
}

inline float sineAt(double phase) { return static_cast<float>(std::sin(kTwoPi * phase)); }

inline void advancePhase(double& phase, double inc) {
  phase += inc;
  if (phase >= 1.0) phase -= std::floor(phase);
  else if (phase < 0.0) phase -= std::floor(phase);
}

// LFO shapes (they run slowly: no band-limiting needed). 0 sine, 1 triangle, 2 square, 3 saw.
inline float lfoShape(int shape, double phase) {
  switch (shape) {
    case 1: return static_cast<float>(phase < 0.5 ? 4.0 * phase - 1.0 : 3.0 - 4.0 * phase);
    case 2: return phase < 0.5 ? 1.f : -1.f;
    case 3: return static_cast<float>(2.0 * phase - 1.0);
    default: return sineAt(phase);
  }
}

// Fast white noise (xorshift), -1..1.
class Noise {
 public:
  explicit Noise(std::uint32_t seed = 0x9E3779B9u) : s_(seed ? seed : 1u) {}
  void seed(std::uint32_t s) { s_ = s ? s : 1u; }
  float next() {
    s_ ^= s_ << 13; s_ ^= s_ >> 17; s_ ^= s_ << 5;
    return static_cast<float>(static_cast<std::int32_t>(s_)) * (1.f / 2147483648.f);
  }
 private:
  std::uint32_t s_;
};

// ---- the stereo panner (Web Audio's StereoPannerNode, equal power) --------------------------------

inline void panStereo(float pan, float inL, float inR, float& outL, float& outR) {
  pan = std::clamp(pan, -1.f, 1.f);
  const float x = pan <= 0 ? pan + 1.f : pan;
  const float gL = std::cos(x * static_cast<float>(kPi) / 2), gR = std::sin(x * static_cast<float>(kPi) / 2);
  if (pan <= 0) { outL = inL + inR * gL; outR = inR * gR; }
  else { outL = inL * gL; outR = inR + inL * gR; }
}

// ---- tanh with first-order antiderivative anti-aliasing ------------------------------------------

class AdaaTanh {
 public:
  float process(float x) {
    const float d = x - prev_;
    float y;
    if (std::fabs(d) < 1e-4f) y = std::tanh(0.5f * (x + prev_));
    else y = (logCosh(x) - logCosh(prev_)) / d;
    prev_ = x;
    return y;
  }
  void reset() { prev_ = 0.f; }
 private:
  static float logCosh(float x) {
    const float a = std::fabs(x);
    return a > 15.f ? a - 0.6931472f : std::log(std::cosh(x));
  }
  float prev_ = 0.f;
};

// ---- a fractional delay line ---------------------------------------------------------------------

class DelayLine {
 public:
  // Capacity in samples (rounded up to a power of two). Call before the audio thread runs.
  void allocate(int samples) {
    int n = 1;
    while (n < samples + 4) n <<= 1;
    mask_ = n - 1;
    buf_.assign(static_cast<std::size_t>(n), 0.f);
    pos_ = 0;
  }
  void clear() { std::fill(buf_.begin(), buf_.end(), 0.f); }
  void write(float x) {
    buf_[static_cast<std::size_t>(pos_)] = x;
    pos_ = (pos_ + 1) & mask_;
  }
  // `delay` samples ago (>= 1), linearly interpolated. Read before writing this sample.
  float read(float delay) const {
    delay = std::clamp(delay, 1.f, static_cast<float>(mask_ - 2));
    const float rp = static_cast<float>(pos_) - delay;
    const float fl = std::floor(rp);
    const int i = static_cast<int>(fl);
    const float f = rp - fl;
    const float a = buf_[static_cast<std::size_t>(i & mask_)], b = buf_[static_cast<std::size_t>((i + 1) & mask_)];
    return a + (b - a) * f;
  }
  int capacity() const { return mask_ - 2; }

 private:
  std::vector<float> buf_;
  int mask_ = 0, pos_ = 0;
};

}  // namespace zk
