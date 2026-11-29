// Core tests: no framework, run with `ctest` or ./zk-tests. Each test is a function; CHECK records
// a failure and carries on.
#include <atomic>
#include <cmath>
#include <cstdio>
#include <functional>
#include <thread>
#include <vector>

#include "spsc.h"
#include "zerkit.h"

namespace {

int failures = 0;

#define CHECK(cond)                                                            \
  do {                                                                         \
    if (!(cond)) {                                                             \
      ++failures;                                                              \
      std::fprintf(stderr, "  FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);   \
    }                                                                          \
  } while (0)

constexpr int kRate = 48000;

struct Buf {
  std::vector<float> l, r;
  explicit Buf(int n) : l(static_cast<std::size_t>(n)), r(static_cast<std::size_t>(n)) {}
  float peak(int from = 0, int to = -1) const {
    if (to < 0) to = static_cast<int>(l.size());
    float p = 0.f;
    for (int i = from; i < to; ++i) p = std::fmax(p, std::fmax(std::fabs(l[static_cast<std::size_t>(i)]), std::fabs(r[static_cast<std::size_t>(i)])));
    return p;
  }
};

// Renders `frames` in blocks of `block`, like a device would. Polls nothing.
void render(ZkCore* c, Buf& b, int from, int frames, int block = 128) {
  for (int i = from; i < from + frames; i += block) {
    const int n = std::min(block, from + frames - i);
    zk_core_render(c, &b.l[static_cast<std::size_t>(i)], &b.r[static_cast<std::size_t>(i)], n);
  }
}

bool send(ZkCore* c, ZkCommandType type, int note = 0, float value = 0.f) {
  const ZkCommand cmd{static_cast<uint32_t>(type), 0, note, value};
  return zk_core_send(c, &cmd);
}

void drain(ZkCore* c) {
  for (ZkEvent e; zk_core_poll(c, &e);) {}
}

// ---- queue ------------------------------------------------------------------------------------

void spscOrderAndFull() {
  zk::Spsc<int, 8> q;
  int v = 0;
  CHECK(!q.pop(v));
  for (int i = 0; i < 8; ++i) CHECK(q.push(i));
  CHECK(!q.push(99));                        // full
  for (int i = 0; i < 8; ++i) CHECK(q.pop(v) && v == i);
  CHECK(!q.pop(v));
  for (int round = 0; round < 100; ++round) {   // wrap around many times
    CHECK(q.push(round));
    CHECK(q.pop(v) && v == round);
  }
}

void spscThreaded() {
  static zk::Spsc<std::uint64_t, 1024> q;
  constexpr std::uint64_t kCount = 2'000'000;
  std::thread producer([] {
    for (std::uint64_t i = 0; i < kCount;)
      if (q.push(i)) ++i;
  });
  std::uint64_t expect = 0, v;
  bool inOrder = true;
  while (expect < kCount)
    if (q.pop(v)) inOrder &= (v == expect++);
  producer.join();
  CHECK(inOrder);
}

// ---- core -------------------------------------------------------------------------------------

void createRejectsBadRates() {
  CHECK(zk_core_create(0) == nullptr);
  CHECK(zk_core_create(-48000) == nullptr);
  CHECK(zk_core_create(NAN) == nullptr);
  CHECK(zk_core_create(1e7) == nullptr);
  ZkCore* c = zk_core_create(44100);
  CHECK(c && zk_core_sample_rate(c) == 44100);
  zk_core_destroy(c);
  zk_core_destroy(nullptr);                  // harmless
}

void silentWithoutNotes() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  render(c, b, 0, kRate);
  CHECK(b.peak() == 0.f);
  zk_core_destroy(c);
}

// A4 should be 440 Hz: count rising zero crossings over a steady stretch.
void noteHasRightPitch() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  send(c, ZK_CMD_NOTE_ON, 69, 1.f);
  render(c, b, 0, kRate);
  int crossings = 0;
  for (int i = kRate / 10; i < kRate / 10 + kRate / 2; ++i)
    crossings += b.l[static_cast<std::size_t>(i - 1)] < 0.f && b.l[static_cast<std::size_t>(i)] >= 0.f;
  CHECK(std::abs(crossings - 220) <= 1);      // half a second of 440 Hz
  CHECK(b.peak() > 0.2f && b.peak() <= 0.26f);
  zk_core_destroy(c);
}

// A command lands at the start of the next render call, exactly.
void commandsLandOnTheBlock() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(1024);
  render(c, b, 0, 300);
  send(c, ZK_CMD_NOTE_ON, 81, 1.f);
  render(c, b, 300, 724);
  CHECK(b.peak(0, 300) == 0.f);
  CHECK(b.peak(301, 310) > 0.f);
  zk_core_destroy(c);
}

void noteOffReleasesToSilence() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  send(c, ZK_CMD_NOTE_ON, 60, 1.f);
  render(c, b, 0, kRate / 2);
  send(c, ZK_CMD_NOTE_OFF, 60);
  render(c, b, kRate / 2, kRate / 2);
  const int released = kRate / 2 + kRate / 20 + 1;   // 50ms release
  CHECK(b.peak(kRate / 2, kRate / 2 + 100) > 0.f);   // still fading
  CHECK(b.peak(released) == 0.f);
  zk_core_destroy(c);
}

void allOffAndGain() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  send(c, ZK_CMD_NOTE_ON, 60, 1.f);
  send(c, ZK_CMD_NOTE_ON, 64, 1.f);
  send(c, ZK_CMD_MASTER_GAIN, 0, 0.f);
  render(c, b, 0, 4800);
  CHECK(b.peak(0, 4800) == 0.f);              // gain 0
  send(c, ZK_CMD_MASTER_GAIN, 0, NAN);        // ignored
  render(c, b, 4800, 4800);
  CHECK(b.peak(4800, 9600) == 0.f);
  send(c, ZK_CMD_MASTER_GAIN, 0, 1.f);
  render(c, b, 9600, 4800);
  CHECK(b.peak(9600, 14400) > 0.3f);          // both notes back
  send(c, ZK_CMD_ALL_OFF);
  render(c, b, 14400, kRate - 14400);
  CHECK(b.peak(14400 + kRate / 20 + 1) == 0.f);
  zk_core_destroy(c);
}

// More notes than voices: the oldest is stolen, nothing breaks, level stays bounded.
void voiceStealing() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate);
  for (int n = 40; n < 64; ++n) send(c, ZK_CMD_NOTE_ON, n, 1.f);
  send(c, ZK_CMD_NOTE_ON, 200, 1.f);          // out of range: ignored
  render(c, b, 0, kRate);
  CHECK(b.peak() > 0.f && b.peak() <= 16 * 0.25f + 1e-3f);
  bool finite = true;
  for (float s : b.l) finite &= std::isfinite(s);
  CHECK(finite);
  zk_core_destroy(c);
}

// Clock events every 10ms of audio, whatever the device's block size.
void clockEventsAreRegular() {
  for (int block : {128, 37, 512, 4096}) {
    ZkCore* c = zk_core_create(kRate);
    Buf b(kRate);
    render(c, b, 0, kRate, block);
    std::vector<std::uint64_t> frames;
    for (ZkEvent e; zk_core_poll(c, &e);) {
      CHECK(e.type == ZK_EVT_CLOCK && e.dropped == 0);
      frames.push_back(e.frame);
    }
    CHECK(frames.size() == 100);
    bool regular = true;
    for (std::size_t i = 0; i < frames.size(); ++i) regular &= frames[i] == (i + 1) * 480;
    CHECK(regular);
    zk_core_destroy(c);
  }
}

// Nobody polling for a while: the queue fills, the audio thread carries on, and the next event
// says how many were lost.
void unpolledEventsAreCounted() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(kRate * 20);
  render(c, b, 0, kRate * 20);                // 2000 clock events into a 1024 queue
  int got = 0;
  for (ZkEvent e; zk_core_poll(c, &e);) ++got;
  CHECK(got == 1024);
  Buf more(480);
  render(c, more, 0, 480);
  ZkEvent e{};
  CHECK(zk_core_poll(c, &e) && e.dropped == 2000 - 1024);
  CHECK(e.frame == 20u * kRate + 480);
  zk_core_destroy(c);
}

// UI and MIDI threads sending while the audio thread renders (run under ZK_TSAN to check races).
void manySendersWhileRendering() {
  ZkCore* c = zk_core_create(kRate);
  std::atomic<bool> stop{false};
  std::thread audio([&] {
    std::vector<float> l(256), r(256);
    while (!stop.load()) {
      zk_core_render(c, l.data(), r.data(), 256);
      drain(c);
    }
  });
  std::atomic<int> sent{0};
  std::vector<std::thread> senders;
  for (int t = 0; t < 4; ++t)
    senders.emplace_back([&, t] {
      for (int i = 0; i < 5000; ++i) {
        const int note = 40 + (t * 7 + i) % 40;
        sent += send(c, ZK_CMD_NOTE_ON, note, 0.5f);
        sent += send(c, ZK_CMD_NOTE_OFF, note);
      }
    });
  for (auto& s : senders) s.join();
  stop = true;
  audio.join();
  CHECK(sent.load() > 0);
  zk_core_destroy(c);
}

// One render call bigger than the core's internal block.
void bigRenderCall() {
  ZkCore* c = zk_core_create(kRate);
  Buf b(10000);
  send(c, ZK_CMD_NOTE_ON, 69, 1.f);
  zk_core_render(c, b.l.data(), b.r.data(), 10000);
  CHECK(b.peak(9000) > 0.2f);
  zk_core_render(c, nullptr, b.r.data(), 10);  // bad arguments: ignored
  zk_core_render(c, b.l.data(), b.r.data(), 0);
  zk_core_destroy(c);
}

}  // namespace

int main() {
  const std::vector<std::pair<const char*, std::function<void()>>> tests = {
      {"spsc order and full", spscOrderAndFull},
      {"spsc threaded", spscThreaded},
      {"create rejects bad rates", createRejectsBadRates},
      {"silent without notes", silentWithoutNotes},
      {"note has right pitch", noteHasRightPitch},
      {"commands land on the block", commandsLandOnTheBlock},
      {"note off releases to silence", noteOffReleasesToSilence},
      {"all off and gain", allOffAndGain},
      {"voice stealing", voiceStealing},
      {"clock events are regular", clockEventsAreRegular},
      {"unpolled events are counted", unpolledEventsAreCounted},
      {"many senders while rendering", manySendersWhileRendering},
      {"big render call", bigRenderCall},
  };
  for (const auto& [name, fn] : tests) {
    const int before = failures;
    fn();
    std::printf("%s %s\n", failures == before ? "ok  " : "FAIL", name);
  }
  std::printf(failures ? "\n%d check(s) failed\n" : "\nall passed\n", failures);
  return failures ? 1 : 0;
}
