// An audio input's rolling history (audioin.js): every frame it captures goes into a big ring,
// stamped with host time, so a take can be cut out of it afterwards, from the bar line before the
// first sound to the bar line where it closed. One writer (the input's audio thread), any number
// of readers on one other thread.
#pragma once

#include <atomic>
#include <cstdint>
#include <vector>

struct ZkCapture {
  explicit ZkCapture(double sampleRate, double seconds);

  // Audio thread: append n frames, the first captured at host time `host`.
  void write(const float* l, const float* r, int n, double host) noexcept;

  std::int64_t written() const noexcept { return written_.load(std::memory_order_acquire); }
  double timeOf(std::int64_t frame) const noexcept;
  std::int64_t frameAt(double host) const noexcept;
  // Frames [from, from + n) into l and r: how many were there (the rest is left at 0).
  std::int64_t read(std::int64_t from, std::int64_t n, float* l, float* r) const noexcept;
  // The first frame at or after `from` whose level reaches `threshold`, or -1.
  std::int64_t find(std::int64_t from, float threshold) const noexcept;

  const double sampleRate;

 private:
  void anchor(std::int64_t& frame, double& host) const noexcept;

  std::vector<float> l_, r_;
  const std::int64_t capacity_;
  std::atomic<std::int64_t> written_{0};
  // The latest block's first frame and host time (a seqlock).
  std::atomic<std::uint32_t> seq_{0};
  std::atomic<std::int64_t> anchorFrame_{0};
  std::atomic<double> anchorHost_{0.0};
};
