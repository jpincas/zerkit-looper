// Sample sets: the audio a sampled instrument, a kit or a clip plays. Built off the audio thread,
// immutable once the core has them.
#pragma once

#include <cstdint>
#include <cstdlib>
#include <vector>

#include "zerkit.h"

namespace zk {

struct Zone {
  std::vector<float> left, right;   // right empty: mono
  double sampleRate = 48000.0;
  int root = 60, lo = 0, hi = 127, velLo = 0, velHi = 127;
  std::int64_t frames() const { return static_cast<std::int64_t>(left.size()); }
  bool stereo() const { return !right.empty(); }
  bool empty() const { return left.empty(); }
};

}  // namespace zk

struct ZkSamples {
  std::vector<zk::Zone> zones;

  // The zone a note plays at a velocity: the one covering it in its velocity layer (or any
  // layer, if none covers the velocity), else the one whose root is nearest. As sampler.js.
  const zk::Zone* pick(int note, float velocity) const {
    const zk::Zone* nearest = nullptr;
    bool anyInVel = false;
    for (const zk::Zone& z : zones)
      if (!z.empty() && velocity >= static_cast<float>(z.velLo) && velocity <= static_cast<float>(z.velHi)) { anyInVel = true; break; }
    for (const zk::Zone& z : zones) {
      if (z.empty()) continue;
      if (anyInVel && !(velocity >= static_cast<float>(z.velLo) && velocity <= static_cast<float>(z.velHi))) continue;
      if (note >= z.lo && note <= z.hi) return &z;
      if (!nearest || std::abs(z.root - note) < std::abs(nearest->root - note)) nearest = &z;
    }
    return nearest;
  }

  // A kit: the zone whose range holds the note, or none (an empty pad).
  const zk::Zone* exact(int note) const {
    for (const zk::Zone& z : zones)
      if (!z.empty() && note >= z.lo && note <= z.hi) return &z;
    return nullptr;
  }
};
