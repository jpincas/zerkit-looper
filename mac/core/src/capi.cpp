// zerkit.h, on top of zk::Core.
#include <cmath>
#include <new>

#include "core.h"
#include "synth.h"
#include "zerkit.h"

struct ZkCore {
  zk::Core core;
  explicit ZkCore(double sampleRate) : core(sampleRate) {}
};

extern "C" {

// ---- sample sets ----

ZkSamples* zk_samples_create(int32_t zone_count) {
  if (zone_count < 0 || zone_count > 4096) return nullptr;
  auto* s = new (std::nothrow) ZkSamples;
  if (s) s->zones.resize(static_cast<std::size_t>(zone_count));
  return s;
}

bool zk_samples_set_zone(ZkSamples* s, int32_t index, const float* left, const float* right, int64_t frames,
                         double sample_rate, int32_t root, int32_t lo, int32_t hi, int32_t vel_lo, int32_t vel_hi) {
  if (!s || index < 0 || index >= static_cast<int32_t>(s->zones.size()) || !left || frames < 0 || !(sample_rate > 0)) return false;
  zk::Zone& z = s->zones[static_cast<std::size_t>(index)];
  z.left.assign(left, left + frames);
  if (right) z.right.assign(right, right + frames);
  else z.right.clear();
  z.sampleRate = sample_rate;
  z.root = root;
  z.lo = lo;
  z.hi = hi;
  z.velLo = vel_lo;
  z.velHi = vel_hi;
  return true;
}

int64_t zk_samples_frames(const ZkSamples* s, int32_t zone) {
  if (!s || zone < 0 || zone >= static_cast<int32_t>(s->zones.size())) return 0;
  return s->zones[static_cast<std::size_t>(zone)].frames();
}

void zk_samples_destroy(ZkSamples* s) { delete s; }

// ---- plugins ----

ZkPlugin* zk_plugin_create(int32_t kind, double sample_rate) {
  if (!(sample_rate >= 8000.0 && sample_rate <= 384000.0)) return nullptr;
  auto* p = new (std::nothrow) ZkPlugin;
  if (!p) return nullptr;
  switch (kind) {
    case ZK_PLUGIN_SYNTH: p->impl = std::make_unique<zk::Synth>(sample_rate); break;
    default: delete p; return nullptr;
  }
  return p;
}

void zk_plugin_destroy(ZkPlugin* p) { delete p; }

// ---- the core ----

ZkCore* zk_core_create(double sample_rate) {
  if (!(sample_rate >= 8000.0 && sample_rate <= 384000.0)) return nullptr;
  return new (std::nothrow) ZkCore(sample_rate);
}

void zk_core_destroy(ZkCore* core) { delete core; }

double zk_core_sample_rate(const ZkCore* core) { return core ? core->core.sampleRate() : 0.0; }

bool zk_core_send(ZkCore* core, const ZkCommand* command) {
  return core && command && core->core.send(*command);
}

void zk_core_render(ZkCore* core, float* left, float* right, int32_t frames, double host_seconds) {
  if (core && left && right && frames > 0) core->core.render(left, right, frames, host_seconds);
}

void zk_core_clock(const ZkCore* core, uint64_t* frame, double* host_seconds) {
  uint64_t f = 0;
  double h = 0;
  if (core) core->core.clock(f, h);
  if (frame) *frame = f;
  if (host_seconds) *host_seconds = h;
}

bool zk_core_poll(ZkCore* core, ZkEvent* event) { return core && event && core->core.poll(*event); }

}  // extern "C"
