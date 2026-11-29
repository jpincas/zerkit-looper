// Per-track FX: a pedalboard of 8 pedals in a row, between a track's volume and its stereo
// position, ported from fx.js. One pedal per Circuit pad column; each has a Mix and three controls,
// all 0-1, and a footswitch. Parameter p*5 + 0 on, 1 mix, 2..4 controls; 40 = the whole board on.
// A pedal only runs while it's on (and its wet signal hasn't faded out).
#pragma once

#include <array>
#include <cstdint>

#include "dsp.h"

namespace zk {

// A feed-forward compressor shaped like Web Audio's DynamicsCompressorNode: a soft knee above the
// threshold, attack and release on the gain reduction, its automatic makeup gain, and its 6ms
// look-ahead (the gain is worked out on the signal before it's delayed, so attacks don't slip
// through with all the makeup gain on them).
class Compressor {
 public:
  void prepare(double sampleRate, bool lookAhead = true) {
    sr_ = sampleRate;
    ahead_ = lookAhead ? static_cast<float>(0.006 * sampleRate) : 0.f;
    dl_.allocate(static_cast<int>(ahead_) + 4);
    dr_.allocate(static_cast<int>(ahead_) + 4);
    set(-24, 12, 30, 0.003, 0.25);
  }
  void set(float thresholdDb, float ratio, float kneeDb, double attack, double release) {
    t_ = thresholdDb;
    r_ = std::max(1.f, ratio);
    k_ = std::max(0.f, kneeDb);
    att_ = static_cast<float>(1.0 - std::exp(-1.0 / (attack * sr_)));
    rel_ = static_cast<float>(1.0 - std::exp(-1.0 / (release * sr_)));
    makeup_ = dbToGain(-0.6f * curve(0.f));
  }
  // Output level (dB) for an input level (dB).
  float curve(float x) const {
    if (x <= t_) return x;
    if (k_ > 0 && x < t_ + k_) return x + (1.f / r_ - 1.f) * (x - t_) * (x - t_) / (2.f * k_);
    const float atKnee = t_ + k_ * (1.f + 1.f / r_) / 2.f;
    return atKnee + (x - t_ - k_) / r_;
  }
  // Processes both channels in place with one gain (linked).
  void process(float& l, float& r) {
    const float level = gainToDb(std::max(std::fabs(l), std::fabs(r)));
    const float want = curve(level) - level;              // <= 0
    reduction_ += (want - reduction_) * (want < reduction_ ? att_ : rel_);
    const float g = dbToGain(reduction_) * makeup_;
    if (ahead_ > 0) {
      const float dl = dl_.read(ahead_), dr = dr_.read(ahead_);
      dl_.write(l);
      dr_.write(r);
      l = dl;
      r = dr;
    }
    l *= g;
    r *= g;
  }
  void reset() {
    reduction_ = 0.f;
    dl_.clear();
    dr_.clear();
  }

 private:
  double sr_ = 48000.0;
  float t_ = -24, r_ = 12, k_ = 30, att_ = 0, rel_ = 0, makeup_ = 1, reduction_ = 0, ahead_ = 288;
  DelayLine dl_, dr_;
};

// The reverb: a feedback delay network (8 lines, Householder mixing, damping in the loop) after
// input diffusion. The browser version convolved with a decaying noise burst; this has the same
// controls (decay time, tone, pre-delay) at a fraction of the cost.
class Reverb {
 public:
  void prepare(double sampleRate);
  void set(double decaySeconds, float tone, double predelaySeconds);
  // Mono in, stereo out (replaces l, r).
  void process(float in, float& l, float& r);
  void reset();

 private:
  static constexpr int kLines = 8;
  double sr_ = 48000.0;
  DelayLine pre_;
  std::array<DelayLine, 4> diff_;
  std::array<float, 4> diffLen_{};
  std::array<DelayLine, kLines> lines_;
  std::array<float, kLines> len_{}, gain_{}, damp_{};
  float dampCoef_ = 0.5f, predelay_ = 1.f, scale_ = 1.f;
  double decay_ = -1, tone_ = -1;
};

class TrackFx {
 public:
  static constexpr int kPedals = 8;
  enum Pedal { Comp, Drive, Filter, Chorus, Phaser, Trem, Delay, Verb };

  void prepare(double sampleRate);
  void setParam(int index, float value);
  void setTempo(double bpm) { bpm_ = bpm; dirty_ = true; }
  // In place. `stereo`: whether the input is stereo; returns whether the output is.
  bool process(float* left, float* right, int frames, bool stereo);
  bool anyOn() const;

 private:
  struct PedalState {
    bool on = false;
    float mix = 0.5f, p[3] = {0, 0, 0};
    Smoothed dry, wet;
    bool running = false;
  };
  void apply();
  void runPedal(int i, float* l, float* r, int frames, float* wl, float* wr);
  void resetPedal(int i);

  double sr_ = 48000.0, bpm_ = 120.0;
  bool boardOn_ = true, dirty_ = true;
  std::array<PedalState, kPedals> ped_{};

  // comp
  Compressor comp_;
  Smoothed compMakeup_;
  // drive
  Smoothed drivePre_, driveLevel_, driveTone_;
  float driveK_ = 1.f, driveNorm_ = 1.f;
  AdaaTanh driveL_, driveR_;
  BiquadState driveTL_, driveTR_;
  BiquadCoefs driveTone_c_;
  // filter
  Smoothed filtHz_, filtQ_, filtDepth_;
  double filtPh_ = 0;
  BiquadState filtL_, filtR_;
  BiquadCoefs filt_c_;
  // chorus
  DelayLine chorusD_[2];
  double chorusPh_ = 0;
  Smoothed chorusRate_, chorusAmt_, chorusFb_;
  float chorusLast_[2] = {0, 0};
  // phaser
  BiquadState phL_[4], phR_[4];
  BiquadCoefs ph_c_;
  double phPh_ = 0;
  Smoothed phRate_, phAmt_, phFb_;
  DelayLine phLoopL_, phLoopR_;
  // tremolo
  double tremPh_ = 0;
  Smoothed tremAmt_, tremBase_;
  // delay
  DelayLine dl_, dr_;
  BiquadState tlS_, trS_;
  BiquadCoefs tone_c_;
  Smoothed delaySecs_, delayHz_, delayFb_;
  // reverb
  Reverb verb_;
  Smoothed verbPre_;
};

}  // namespace zk
