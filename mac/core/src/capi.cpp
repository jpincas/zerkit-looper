// zerkit.h, on top of zk::Core.
#include <new>

#include "core.h"
#include "zerkit.h"

struct ZkCore {
  zk::Core core;
  explicit ZkCore(double sampleRate) : core(sampleRate) {}
};

extern "C" {

ZkCore* zk_core_create(double sample_rate) {
  if (!(sample_rate >= 8000.0 && sample_rate <= 384000.0)) return nullptr;
  return new (std::nothrow) ZkCore(sample_rate);
}

void zk_core_destroy(ZkCore* core) { delete core; }

double zk_core_sample_rate(const ZkCore* core) { return core ? core->core.sampleRate() : 0.0; }

bool zk_core_send(ZkCore* core, const ZkCommand* command) {
  return core && command && core->core.send(*command);
}

void zk_core_render(ZkCore* core, float* left, float* right, int32_t frames) {
  if (core && left && right && frames > 0) core->core.render(left, right, frames);
}

bool zk_core_poll(ZkCore* core, ZkEvent* event) { return core && event && core->core.poll(*event); }

}  // extern "C"
