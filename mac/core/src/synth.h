// The synth, plugin #1: a subtractive synth, ported from the browser version (synth.js), where it
// was made of Web Audio nodes. The same columns, laid out for the Circuit's 8 pad columns:
//   Saw · Square · Sine · Noise | Filter | Filter env · Amp env | LFO
// Each column: on, a main knob and three controls, all 0-1 (zerkit.h has the parameter indexes).
// A note is one voice: the oscillators that are on -> filter -> amp, with its own envelopes; the
// LFO is shared by the track's voices. Turning a control changes the notes already sounding.
#pragma once

#include <array>
#include <cstdint>

#include "dsp.h"
#include "voices.h"

namespace zk {

class Synth final : public Plugin {
 public:
  static constexpr int kVoices = 16;   // poly; the oldest note makes way
  static constexpr int kCols = 8;
  enum Col { Saw, Square, Sine, NoiseCol, Filter, FEnv, Amp, Lfo };

  explicit Synth(double sampleRate);

  void setParam(int index, float value) override;
  void setTempo(double bpm) override { bpm_ = bpm; }
  void noteOn(int note, float velocity, std::uint32_t id, bool scheduled) override;
  void release(std::uint32_t id) override;
  void kill(bool scheduledOnly) override;
  bool render(float* left, float* right, int frames) override;
  bool active() const override;

  // For tests.
  int voicesSounding() const;

 private:
  struct ColParams { bool on = false; float main = 0.f; float p[3] = {0.f, 0.f, 0.f}; };

  // An envelope like a Web Audio param driven by linearRampToValueAtTime / setTargetAtTime.
  struct Env {
    enum Stage : std::uint8_t { Ramp, Target } stage = Target;
    float value = 0.f, from = 0.f, to = 0.f, target = 0.f, coef = 0.f;
    std::int64_t len = 0, pos = 0;
    double sr = 48000.0;
    // Linear to `peak` over a seconds, then towards `sustain` with time constant tau.
    void attack(float peak, double a, float sustain, double tau) {
      from = value;
      to = peak;
      len = std::max<std::int64_t>(1, static_cast<std::int64_t>(a * sr));
      pos = 0;
      stage = Ramp;
      target = sustain;
      setTau(tau);
    }
    void towards(float t, double tau) {
      stage = Target;
      target = t;
      setTau(tau);
    }
    void setTau(double tau) { coef = tau <= 0 ? 1.f : static_cast<float>(1.0 - std::exp(-1.0 / (tau * sr))); }
    float next() {
      if (stage == Ramp) {
        ++pos;
        value = from + (to - from) * static_cast<float>(pos) / static_cast<float>(len);
        if (pos >= len) { value = to; stage = Target; }
      } else {
        value += (target - value) * coef;
      }
      return value;
    }
  };

  struct Voice {
    bool on = false, scheduled = false, released = false, dying = false;
    bool has[4] = {false, false, false, false};   // the oscillators on when the note began
    int note = 60;
    float vel = 100.f;
    std::uint32_t id = 0;
    std::uint64_t age = 0;
    std::int64_t endIn = -1;          // frames left once released or killed
    Smoothed pitch;                   // cents from `note` (glide)
    Env amp, fenv;
    // Oscillators.
    double sawPh[3] = {0, 0.33, 0.67}, sqPh = 0, carPh = 0, modPh = 0;
    Smoothed sawLvl, sawSide, sawCents, sawSpread, sqLvl, sqCents, sineLvl, sineCents, fmAmt, modRatio, noiseLvl;
    float duty = 0.5f;
    // Noise: stereo, through its own lowpass, with its own decay.
    Noise noiseL{0x1234567u}, noiseR{0x89ABCDEu};
    BiquadState nfL, nfR;
    BiquadCoefs nf;
    Smoothed noiseHz, noiseQ;
    float noiseEnv = 1.f, noiseCoef = 0.f;
    // The filter: two biquads.
    BiquadState f1L, f1R, f2L, f2R;
    BiquadCoefs f1, f2;
    FilterType t1 = FilterType::Bypass, t2 = FilterType::Bypass;
    Smoothed cutoff, keyCents, q1, q2, fenvAmt;
  };

  void startVoice(Voice& v, int note, float vel, std::uint32_t id, bool scheduled, int fromNote);
  void apply(Voice& v, bool first);
  void trigger(Voice& v, float vel);
  void hold(Voice& v);
  void glideTo(Voice& v, int note);
  void releaseVoice(Voice& v);
  void killVoice(Voice& v);
  void envShapes(double& a, double& d, float& s, double& r, double& fa, double& fd, float& fs) const;
  void applyAll();
  void applyTrack();
  bool renderVoice(Voice& v, float* left, float* right, int frames, const float* lfo);
  Voice* findVoice(std::uint32_t id);
  Voice& freeVoice();
  int mode() const;

  double sr_;
  double bpm_ = 120.0;
  std::array<ColParams, kCols> cols_{};
  float params_[ZK_SYNTH_PARAMS] = {};
  std::array<Voice, kVoices> voices_{};
  std::uint64_t clock_ = 0;

  // The shared LFO and output.
  double lfoPh_ = 0.0;
  Smoothed out_, pitchLfo_, filterLfo_, ampLfo_, tremBase_;
  float lfoBuf_[512] = {};

  // Mono and legato: one voice, the notes held down (newest last).
  struct Held { int note; float vel; std::uint32_t id; bool scheduled; };
  std::array<Held, 32> held_{};
  int heldCount_ = 0;
  Voice* mono_ = nullptr;
  std::uint32_t currentId_ = 0;
  bool hasCurrent_ = false;
  int lastNote_ = -1;
};

}  // namespace zk
