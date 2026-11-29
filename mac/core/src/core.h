// The audio core: everything that makes sound. The app drives it with commands and reads back
// events; the audio thread calls render(). See zerkit.h for the thread rules.
#pragma once

#include <cstdint>
#include <mutex>

#include "spsc.h"
#include "testsynth.h"
#include "zerkit.h"

namespace zk {

class Core {
 public:
  static constexpr int kMaxBlock = 512;   // render() works in chunks no bigger than this

  explicit Core(double sampleRate);

  double sampleRate() const noexcept { return sampleRate_; }

  bool send(const ZkCommand& command);                        // any non-audio thread
  void render(float* left, float* right, int frames) noexcept;  // audio thread
  bool poll(ZkEvent& event) noexcept;                         // one consumer thread

 private:
  void apply(const ZkCommand& command) noexcept;
  void renderBlock(float* left, float* right, int frames) noexcept;
  void meter(const float* left, const float* right, int frames) noexcept;

  const double sampleRate_;
  const std::uint64_t clockEvery_;   // frames between clock events (~10ms)

  std::mutex sendLock_;              // between senders only
  Spsc<ZkCommand, 4096> commands_;
  Spsc<ZkEvent, 1024> events_;

  TestSynth synth_;
  float masterGain_ = 1.f;

  std::uint64_t frame_ = 0;
  std::uint64_t nextClock_ = 0;
  float peakL_ = 0.f, peakR_ = 0.f;
  std::uint32_t dropped_ = 0;
};

}  // namespace zk
