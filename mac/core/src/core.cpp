#include "core.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "denormals.h"

namespace zk {

Core::Core(double sampleRate)
    : sampleRate_(sampleRate), clockEvery_(std::max<std::uint64_t>(1, static_cast<std::uint64_t>(sampleRate / 100.0))) {
  synth_.prepare(sampleRate);
  nextClock_ = clockEvery_;
}

bool Core::send(const ZkCommand& command) {
  std::lock_guard<std::mutex> lock(sendLock_);
  return commands_.push(command);
}

bool Core::poll(ZkEvent& event) noexcept { return events_.pop(event); }

void Core::render(float* left, float* right, int frames) noexcept {
  FlushDenormals ftz;
  ZkCommand c;
  while (commands_.pop(c)) apply(c);

  while (frames > 0) {
    const int n = std::min(frames, kMaxBlock);
    renderBlock(left, right, n);
    left += n;
    right += n;
    frames -= n;
  }
}

void Core::apply(const ZkCommand& c) noexcept {
  switch (c.type) {
    case ZK_CMD_NOTE_ON:
      if (c.note >= 0 && c.note < 128) synth_.noteOn(c.note, std::clamp(c.value, 0.f, 1.f));
      break;
    case ZK_CMD_NOTE_OFF:
      synth_.noteOff(c.note);
      break;
    case ZK_CMD_ALL_OFF:
      synth_.allOff();
      break;
    case ZK_CMD_MASTER_GAIN:
      if (std::isfinite(c.value)) masterGain_ = std::max(0.f, c.value);
      break;
    default:
      break;   // unknown commands are ignored, so an older core never misreads a newer app
  }
}

void Core::renderBlock(float* left, float* right, int frames) noexcept {
  const auto bytes = static_cast<std::size_t>(frames) * sizeof(float);
  std::memset(left, 0, bytes);
  std::memset(right, 0, bytes);

  synth_.render(left, right, frames);

  for (int i = 0; i < frames; ++i) {
    left[i] *= masterGain_;
    right[i] *= masterGain_;
  }
  meter(left, right, frames);
}

// Peaks over each ~10ms window, then a clock event the app uses for the playhead and meters.
void Core::meter(const float* left, const float* right, int frames) noexcept {
  int i = 0;
  while (i < frames) {
    const auto untilClock = static_cast<int>(std::min<std::uint64_t>(nextClock_ - frame_, static_cast<std::uint64_t>(frames - i)));
    for (int j = i; j < i + untilClock; ++j) {
      peakL_ = std::max(peakL_, std::fabs(left[j]));
      peakR_ = std::max(peakR_, std::fabs(right[j]));
    }
    i += untilClock;
    frame_ += static_cast<std::uint64_t>(untilClock);
    if (frame_ == nextClock_) {
      const ZkEvent e{ZK_EVT_CLOCK, dropped_, frame_, peakL_, peakR_};
      if (events_.push(e)) dropped_ = 0;
      else ++dropped_;
      peakL_ = peakR_ = 0.f;
      nextClock_ += clockEvery_;
    }
  }
}

}  // namespace zk
