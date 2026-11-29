// A throwaway sine synth that proves the pipeline end to end (command in, sound out). It goes
// when the first real plugin (the synth) arrives in phase 3.
#pragma once

#include <array>
#include <cmath>
#include <cstdint>

namespace zk {

class TestSynth {
 public:
  static constexpr int kVoices = 16;

  void prepare(double sampleRate) noexcept {
    sampleRate_ = sampleRate;
    attackStep_ = static_cast<float>(1.0 / (0.005 * sampleRate));   // 5ms
    releaseStep_ = static_cast<float>(1.0 / (0.050 * sampleRate));  // 50ms
  }

  void noteOn(int note, float velocity) noexcept {
    Voice& v = pick(note);
    v.note = note;
    v.stage = Stage::Attack;
    v.amp = 0.25f * velocity;
    v.inc = 2.0 * kPi * 440.0 * std::exp2((note - 69) / 12.0) / sampleRate_;
    v.age = ++clock_;
  }

  void noteOff(int note) noexcept {
    for (Voice& v : voices_)
      if (v.note == note && (v.stage == Stage::Attack || v.stage == Stage::Hold)) v.stage = Stage::Release;
  }

  void allOff() noexcept {
    for (Voice& v : voices_)
      if (v.stage != Stage::Idle) v.stage = Stage::Release;
  }

  int active() const noexcept {
    int n = 0;
    for (const Voice& v : voices_) n += v.stage != Stage::Idle;
    return n;
  }

  // Adds into the buffers.
  void render(float* left, float* right, int frames) noexcept {
    for (Voice& v : voices_) {
      if (v.stage == Stage::Idle) continue;
      for (int i = 0; i < frames; ++i) {
        switch (v.stage) {
          case Stage::Attack:
            v.env += attackStep_;
            if (v.env >= 1.f) { v.env = 1.f; v.stage = Stage::Hold; }
            break;
          case Stage::Release:
            v.env -= releaseStep_;
            if (v.env <= 0.f) { v.env = 0.f; v.stage = Stage::Idle; }
            break;
          default: break;
        }
        const float s = static_cast<float>(std::sin(v.phase)) * v.amp * v.env;
        v.phase += v.inc;
        if (v.phase >= 2.0 * kPi) v.phase -= 2.0 * kPi;
        left[i] += s;
        right[i] += s;
        if (v.stage == Stage::Idle) break;
      }
    }
  }

 private:
  static constexpr double kPi = 3.14159265358979323846;
  enum class Stage : std::uint8_t { Idle, Attack, Hold, Release };
  struct Voice {
    Stage stage = Stage::Idle;
    int note = -1;
    float env = 0.f, amp = 0.f;
    double phase = 0.0, inc = 0.0;
    std::uint64_t age = 0;
  };

  // The same note retriggers its voice; otherwise a free one; otherwise steal the oldest.
  Voice& pick(int note) noexcept {
    for (Voice& v : voices_)
      if (v.stage != Stage::Idle && v.note == note) return v;
    for (Voice& v : voices_)
      if (v.stage == Stage::Idle) { v.phase = 0.0; v.env = 0.f; return v; }
    Voice* oldest = &voices_[0];
    for (Voice& v : voices_)
      if (v.age < oldest->age) oldest = &v;
    return *oldest;
  }

  std::array<Voice, kVoices> voices_{};
  double sampleRate_ = 48000.0;
  float attackStep_ = 0.f, releaseStep_ = 0.f;
  std::uint64_t clock_ = 0;
};

}  // namespace zk
