// What plays inside a track: sampled notes (instruments and kits), recorded clips, and the
// interface every plugin implements. All preallocated: nothing here allocates on the audio thread.
#pragma once

#include <array>
#include <cmath>
#include <cstdint>

#include "dsp.h"
#include "samples.h"

namespace zk {

// ---- plugins: the built-in instruments ---------------------------------------------------------

class Plugin {
 public:
  virtual ~Plugin() = default;
  virtual void setParam(int index, float value) = 0;
  virtual void setTempo(double bpm) = 0;
  // A note starts now. `id` names it for release(); `scheduled`: from a loop (cancel stops it).
  virtual void noteOn(int note, float velocity, std::uint32_t id, bool scheduled) = 0;
  virtual void release(std::uint32_t id) = 0;
  // Stop notes fast: the scheduled ones, or all.
  virtual void kill(bool scheduledOnly) = 0;
  // Adds into the buffers. True if what it played is stereo (else left = right, a mono sound).
  virtual bool render(float* left, float* right, int frames) = 0;
  virtual bool active() const = 0;
};

// ---- sampled notes --------------------------------------------------------------------------------

// A note from a sample set. Pitched (a sampled instrument: re-pitched from the zone's root, a
// short fade in, the instrument's release when let go) or one-shot (a kit pad: as recorded,
// plays to its end).
struct SampleVoice {
  const ZkSamples* set = nullptr;
  const Zone* zone = nullptr;
  std::uint32_t id = 0;
  std::uint64_t age = 0;
  bool scheduled = false, oneShot = false;
  double pos = 0.0, rate = 1.0;
  // Envelope: a linear rise to `peak`, then hold; released: towards 0 with time constant `tau`.
  float gain = 0.f, peak = 1.f, rise = 0.f, tau = 0.f, coef = 0.f;
  std::int64_t riseLeft = 0, endIn = -1, holdOff = 0;   // holdOff: frames before a release may start
  bool releasing = false, pendingRelease = false;
  float pendingTau = 0.f;
  std::int64_t pendingEnd = 0;

  bool free() const { return zone == nullptr; }
};

class SamplerPool {
 public:
  static constexpr int kVoices = 48;
  static constexpr float kLevel = 1.4f;   // sampled instruments, against the kits (sampler.js)

  void prepare(double sampleRate) { sampleRate_ = sampleRate; }

  // A sampled instrument's note (velocity 0-127).
  void notePitched(const ZkSamples* set, int note, float vel, float release, std::uint32_t id, bool scheduled) {
    const Zone* z = set ? set->pick(note, vel) : nullptr;
    if (!z) return;
    SampleVoice& v = grab();
    start(v, set, z, id, scheduled, false);
    v.rate = std::exp2((note - z->root) / 12.0) * z->sampleRate / sampleRate_;
    v.peak = kLevel * (0.25f + 0.75f * std::pow(vel / 127.f, 1.5f));
    v.gain = 0.f;
    v.riseLeft = std::max<std::int64_t>(1, static_cast<std::int64_t>(0.004 * sampleRate_));
    v.rise = v.peak / static_cast<float>(v.riseLeft);
    v.holdOff = static_cast<std::int64_t>(0.01 * sampleRate_);
    v.tau = release / 4.f;
    v.pendingEnd = static_cast<std::int64_t>(release * 1.5f * sampleRate_);
  }

  // A kit pad (velocity 0-127): the note's own zone, or nothing for an empty pad.
  void noteKit(const ZkSamples* set, int note, float vel, std::uint32_t id, bool scheduled) {
    const Zone* z = set ? set->exact(note) : nullptr;
    if (!z) return;
    SampleVoice& v = grab();
    start(v, set, z, id, scheduled, true);
    v.rate = z->sampleRate / sampleRate_;
    v.peak = v.gain = vel / 127.f;
    v.riseLeft = 0;
  }

  void release(std::uint32_t id) {
    for (SampleVoice& v : voices_)
      if (!v.free() && v.id == id && !v.oneShot && !v.releasing) beginRelease(v, v.tau, v.pendingEnd);
  }

  void kill(bool scheduledOnly) {
    for (SampleVoice& v : voices_)
      if (!v.free() && (!scheduledOnly || v.scheduled)) fadeOut(v);
  }

  void killSet(const ZkSamples* set) {
    for (SampleVoice& v : voices_)
      if (v.set == set) v = SampleVoice{};
  }

  bool active() const {
    for (const SampleVoice& v : voices_)
      if (!v.free()) return true;
    return false;
  }

  bool render(float* left, float* right, int frames) {
    bool stereo = false;
    for (SampleVoice& v : voices_) {
      if (v.free()) continue;
      stereo |= v.zone->stereo();
      renderVoice(v, left, right, frames);
    }
    return stereo;
  }

 private:
  SampleVoice& grab() {
    for (SampleVoice& v : voices_)
      if (v.free()) return v;
    SampleVoice* oldest = &voices_[0];
    for (SampleVoice& v : voices_)
      if (v.age < oldest->age) oldest = &v;
    return *oldest;
  }

  void start(SampleVoice& v, const ZkSamples* set, const Zone* z, std::uint32_t id, bool scheduled, bool oneShot) {
    v = SampleVoice{};
    v.set = set;
    v.zone = z;
    v.id = id;
    v.scheduled = scheduled;
    v.oneShot = oneShot;
    v.age = ++clock_;
  }

  void beginRelease(SampleVoice& v, float tau, std::int64_t endIn) {
    if (v.holdOff > 0) {                     // too soon after the start: release once it may
      v.pendingRelease = true;
      v.pendingTau = tau;
      v.pendingEnd = endIn;
      return;
    }
    v.releasing = true;
    v.riseLeft = 0;
    v.coef = tau <= 0 ? 1.f : static_cast<float>(1.0 - std::exp(-1.0 / (tau * sampleRate_)));
    v.endIn = std::max<std::int64_t>(1, endIn);
  }

  void fadeOut(SampleVoice& v) {
    v.holdOff = 0;
    v.pendingRelease = false;
    beginRelease(v, 0.005f, static_cast<std::int64_t>(0.03 * sampleRate_));
  }

  // Cubic Hermite interpolation.
  static float sampleAt(const std::vector<float>& d, double pos) {
    const auto n = static_cast<std::int64_t>(d.size());
    const auto i = static_cast<std::int64_t>(pos);
    const float f = static_cast<float>(pos - static_cast<double>(i));
    auto at = [&](std::int64_t k) { return k >= 0 && k < n ? d[static_cast<std::size_t>(k)] : 0.f; };
    const float xm1 = at(i - 1), x0 = at(i), x1 = at(i + 1), x2 = at(i + 2);
    const float c1 = 0.5f * (x1 - xm1), c2 = xm1 - 2.5f * x0 + 2.f * x1 - 0.5f * x2, c3 = 0.5f * (x2 - xm1) + 1.5f * (x0 - x1);
    return ((c3 * f + c2) * f + c1) * f + x0;
  }

  void renderVoice(SampleVoice& v, float* left, float* right, int frames) {
    const Zone& z = *v.zone;
    const double end = static_cast<double>(z.frames());
    const bool st = z.stereo();
    for (int i = 0; i < frames; ++i) {
      if (v.pos >= end) { v = SampleVoice{}; return; }
      if (v.riseLeft > 0) {
        v.gain = std::min(v.peak, v.gain + v.rise);
        if (--v.riseLeft == 0) v.gain = v.peak;
      }
      if (v.holdOff > 0 && --v.holdOff == 0 && v.pendingRelease) {
        v.pendingRelease = false;
        beginRelease(v, v.pendingTau, v.pendingEnd);
      }
      if (v.releasing) {
        v.gain -= v.gain * v.coef;
        if (--v.endIn <= 0) { v = SampleVoice{}; return; }
      }
      const float l = sampleAt(z.left, v.pos);
      const float r = st ? sampleAt(z.right, v.pos) : l;
      left[i] += l * v.gain;
      right[i] += r * v.gain;
      v.pos += v.rate;
    }
  }

  std::array<SampleVoice, kVoices> voices_{};
  double sampleRate_ = 48000.0;
  std::uint64_t clock_ = 0;
};

// ---- recorded clips (audio tracks) -----------------------------------------------------------------

// A clip plays at unity, from an offset (in output frames), re-sampled if it was recorded at
// another rate than the output's.
struct ClipVoice {
  const ZkSamples* set = nullptr;
  double pos = 0.0, rate = 1.0;
  bool fading = false;
  float gain = 1.f, step = 0.f;
};

class ClipPool {
 public:
  static constexpr int kVoices = 32;

  void prepare(double sampleRate) {
    sampleRate_ = sampleRate;
    fadeFrames_ = std::max(1, static_cast<int>(0.005 * sampleRate));
  }

  void play(const ZkSamples* set, std::int64_t offset) {
    if (!set || set->zones.empty() || set->zones[0].empty()) return;
    const double rate = set->zones[0].sampleRate / sampleRate_;
    const double pos = static_cast<double>(std::max<std::int64_t>(0, offset)) * rate;
    if (pos >= static_cast<double>(set->zones[0].frames())) return;
    for (ClipVoice& v : voices_)
      if (!v.set) { v = ClipVoice{set, pos, rate, false, 1.f, 0.f}; return; }
  }

  void kill() {
    for (ClipVoice& v : voices_)
      if (v.set && !v.fading) { v.fading = true; v.step = 1.f / static_cast<float>(fadeFrames_); }
  }

  void killSet(const ZkSamples* set) {
    for (ClipVoice& v : voices_)
      if (v.set == set) v = ClipVoice{};
  }

  bool active() const {
    for (const ClipVoice& v : voices_)
      if (v.set) return true;
    return false;
  }

  bool render(float* left, float* right, int frames) {
    bool stereo = false;
    for (ClipVoice& v : voices_) {
      if (!v.set) continue;
      const Zone& z = v.set->zones[0];
      stereo |= z.stereo();
      const auto n = static_cast<double>(z.frames());
      for (int i = 0; i < frames; ++i) {
        if (v.pos >= n - 1 || v.gain <= 0.f) { v = ClipVoice{}; break; }
        const auto k = static_cast<std::size_t>(v.pos);
        const float f = static_cast<float>(v.pos - static_cast<double>(k));
        const float l = z.left[k] + (z.left[k + 1] - z.left[k]) * f;
        const float r = z.stereo() ? z.right[k] + (z.right[k + 1] - z.right[k]) * f : l;
        left[i] += l * v.gain;
        right[i] += r * v.gain;
        v.pos += v.rate;
        if (v.fading) v.gain -= v.step;
      }
    }
    return stereo;
  }

 private:
  std::array<ClipVoice, kVoices> voices_{};
  double sampleRate_ = 48000.0;
  int fadeFrames_ = 240;
};

// ---- the metronome --------------------------------------------------------------------------------

// A soft tick: a sine with a 3ms rise, then an exponential fall to 0.001 at 50ms, over at 60ms.
// The bar's first beat is higher and louder (audio.js).
class Clicks {
 public:
  void prepare(double sampleRate) { sampleRate_ = sampleRate; }

  void play(bool accent) {
    for (Click& c : clicks_)
      if (!c.on) {
        c = Click{};
        c.on = true;
        c.inc = (accent ? 1320.0 : 880.0) / sampleRate_;
        c.peak = accent ? 1.f : 0.6f;
        return;
      }
  }

  void kill() {
    for (Click& c : clicks_) c.on = false;
  }

  void render(float* out, int frames) {
    const double rise = 0.003 * sampleRate_, fall = 0.047 * sampleRate_, stop = 0.06 * sampleRate_;
    for (Click& c : clicks_) {
      if (!c.on) continue;
      for (int i = 0; i < frames; ++i) {
        if (c.n >= stop) { c.on = false; break; }
        float g;
        if (c.n < rise) g = c.peak * static_cast<float>(c.n / rise);
        else if (c.n < rise + fall) g = c.peak * static_cast<float>(std::pow(0.001 / c.peak, (c.n - rise) / fall));
        else g = 0.001f;
        out[i] += sineAt(c.phase) * g;
        advancePhase(c.phase, c.inc);
        c.n += 1.0;
      }
    }
  }

 private:
  struct Click {
    bool on = false;
    double phase = 0.0, inc = 0.0, n = 0.0;
    float peak = 1.f;
  };
  std::array<Click, 8> clicks_{};
  double sampleRate_ = 48000.0;
};

}  // namespace zk
