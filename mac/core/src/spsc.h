// A fixed-size, lock-free, single-producer single-consumer ring buffer: how the UI talks to the
// audio thread and back without either one ever waiting on the other.
//
// push() and pop() never allocate, lock or block: when the ring is full push() returns false,
// when it's empty pop() does. T must be trivially copyable (commands and events are plain structs).
#pragma once

#include <array>
#include <atomic>
#include <cstddef>
#include <new>
#include <type_traits>

namespace zk {

// Keeps the producer's and consumer's counters on separate cache lines, so they don't thrash.
inline constexpr std::size_t kCacheLine = 64;

template <typename T, std::size_t N>
class Spsc {
  static_assert(N >= 2 && (N & (N - 1)) == 0, "capacity must be a power of two");
  static_assert(std::is_trivially_copyable_v<T>, "items are copied byte for byte");

 public:
  // Producer side.
  bool push(const T& item) noexcept {
    const std::size_t head = head_.load(std::memory_order_relaxed);
    if (head - tailCache_ == N) {                                   // looks full: check for real
      tailCache_ = tail_.load(std::memory_order_acquire);
      if (head - tailCache_ == N) return false;
    }
    slots_[head & (N - 1)] = item;
    head_.store(head + 1, std::memory_order_release);
    return true;
  }

  // Consumer side.
  bool pop(T& item) noexcept {
    const std::size_t tail = tail_.load(std::memory_order_relaxed);
    if (tail == headCache_) {                                       // looks empty: check for real
      headCache_ = head_.load(std::memory_order_acquire);
      if (tail == headCache_) return false;
    }
    item = slots_[tail & (N - 1)];
    tail_.store(tail + 1, std::memory_order_release);
    return true;
  }

  static constexpr std::size_t capacity() noexcept { return N; }

 private:
  // The counters only ever grow; a slot is counter & (N - 1). Wrapping at 2^64 never happens.
  alignas(kCacheLine) std::atomic<std::size_t> head_{0};   // written by the producer
  std::size_t tailCache_{0};                               // producer's last look at tail_
  alignas(kCacheLine) std::atomic<std::size_t> tail_{0};   // written by the consumer
  std::size_t headCache_{0};                               // consumer's last look at head_
  alignas(kCacheLine) std::array<T, N> slots_{};
};

}  // namespace zk
