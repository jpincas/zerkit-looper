#include "capture.h"

#include <algorithm>
#include <cmath>
#include <new>

#include "zerkit.h"

ZkCapture::ZkCapture(double sr, double seconds)
    : sampleRate(sr), capacity_(std::max<std::int64_t>(1, static_cast<std::int64_t>(sr * seconds))) {
  l_.assign(static_cast<std::size_t>(capacity_), 0.f);
  r_.assign(static_cast<std::size_t>(capacity_), 0.f);
}

void ZkCapture::write(const float* l, const float* r, int n, double host) noexcept {
  if (n <= 0 || !l) return;
  const std::int64_t at = written_.load(std::memory_order_relaxed);
  for (int i = 0; i < n; ++i) {
    const auto k = static_cast<std::size_t>((at + i) % capacity_);
    l_[k] = l[i];
    r_[k] = r ? r[i] : l[i];
  }
  seq_.fetch_add(1, std::memory_order_acq_rel);
  anchorFrame_.store(at, std::memory_order_relaxed);
  anchorHost_.store(host, std::memory_order_relaxed);
  seq_.fetch_add(1, std::memory_order_release);
  written_.store(at + n, std::memory_order_release);
}

void ZkCapture::anchor(std::int64_t& frame, double& host) const noexcept {
  for (;;) {
    const std::uint32_t s0 = seq_.load(std::memory_order_acquire);
    if (s0 & 1u) continue;
    frame = anchorFrame_.load(std::memory_order_relaxed);
    host = anchorHost_.load(std::memory_order_relaxed);
    std::atomic_thread_fence(std::memory_order_acquire);
    if (seq_.load(std::memory_order_relaxed) == s0) return;
  }
}

double ZkCapture::timeOf(std::int64_t frame) const noexcept {
  std::int64_t af;
  double ah;
  anchor(af, ah);
  return ah + static_cast<double>(frame - af) / sampleRate;
}

std::int64_t ZkCapture::frameAt(double host) const noexcept {
  std::int64_t af;
  double ah;
  anchor(af, ah);
  return af + static_cast<std::int64_t>(std::llround((host - ah) * sampleRate));
}

std::int64_t ZkCapture::read(std::int64_t from, std::int64_t n, float* l, float* r) const noexcept {
  const std::int64_t end = written_.load(std::memory_order_acquire);
  const std::int64_t oldest = std::max<std::int64_t>(0, end - capacity_ + 1);
  std::int64_t got = 0;
  for (std::int64_t i = 0; i < n; ++i) {
    const std::int64_t f = from + i;
    if (f < oldest || f >= end) continue;
    const auto k = static_cast<std::size_t>(f % capacity_);
    if (l) l[i] = l_[k];
    if (r) r[i] = r_[k];
    ++got;
  }
  return got;
}

std::int64_t ZkCapture::find(std::int64_t from, float threshold) const noexcept {
  const std::int64_t end = written_.load(std::memory_order_acquire);
  for (std::int64_t f = std::max<std::int64_t>({from, 0, end - capacity_ + 1}); f < end; ++f) {
    const auto k = static_cast<std::size_t>(f % capacity_);
    if (std::fabs(l_[k]) >= threshold || std::fabs(r_[k]) >= threshold) return f;
  }
  return -1;
}

extern "C" {

ZkCapture* zk_capture_create(double sample_rate, double seconds) {
  if (!(sample_rate >= 8000.0 && sample_rate <= 384000.0) || !(seconds > 0 && seconds <= 600)) return nullptr;
  return new (std::nothrow) ZkCapture(sample_rate, seconds);
}
void zk_capture_destroy(ZkCapture* c) { delete c; }
void zk_capture_write(ZkCapture* c, const float* l, const float* r, int32_t n, double host) { if (c) c->write(l, r, n, host); }
int64_t zk_capture_written(const ZkCapture* c) { return c ? c->written() : 0; }
double zk_capture_time_of(const ZkCapture* c, int64_t frame) { return c ? c->timeOf(frame) : 0; }
int64_t zk_capture_frame_at(const ZkCapture* c, double host) { return c ? c->frameAt(host) : 0; }
int64_t zk_capture_read(const ZkCapture* c, int64_t from, int64_t n, float* l, float* r) { return c ? c->read(from, n, l, r) : 0; }
int64_t zk_capture_find(const ZkCapture* c, int64_t from, float threshold) { return c ? c->find(from, threshold) : -1; }
double zk_capture_sample_rate(const ZkCapture* c) { return c ? c->sampleRate : 0; }

}  // extern "C"
