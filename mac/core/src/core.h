// The audio core: everything that makes sound. The app drives it with commands and reads back
// events; the audio thread calls render(). See zerkit.h for the thread rules.
//
// Signal flow (as audio.js had it):
//   each track: its instrument -> volume -> FX -> stereo position
//     -> instruments, kits, synth: "master" (x0.2) -> compressor -> music
//     -> audio tracks: straight to music (a loop plays back at the level it was recorded)
//   music -> master filter (low-pass, then high-pass) -> master volume -> out; the click joins
//   after the filter.
#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>

#include "dsp.h"
#include "fx.h"
#include "samples.h"
#include "spsc.h"
#include "voices.h"
#include "zerkit.h"

struct ZkPlugin {
  std::unique_ptr<zk::Plugin> impl;
};

namespace zk {

class Core {
 public:
  static constexpr int kMaxBlock = 512;   // render() works in chunks no bigger than this

  explicit Core(double sampleRate);

  double sampleRate() const noexcept { return sampleRate_; }

  bool send(const ZkCommand& command);                                          // any non-audio thread
  void render(float* left, float* right, int frames, double hostSeconds) noexcept;   // audio thread
  bool poll(ZkEvent& event) noexcept;                                           // one consumer thread
  void clock(std::uint64_t& frame, double& hostSeconds) const noexcept;

 private:
  // Something timed, waiting in the scheduler for its frame.
  struct Timed {
    std::uint64_t frame = 0, seq = 0, off = 0;
    std::uint32_t id = 0;
    std::uint8_t type = 0, track = 0;
    std::int16_t note = 0;
    float vel = 0.f;
    const ZkSamples* clip = nullptr;
  };
  enum TimedType : std::uint8_t { NoteStart, NoteEnd, ClipStart, ClickAt };

  struct Track {
    ZkInstrumentKind kind = ZK_INST_NONE;
    const ZkSamples* samples = nullptr;
    float release = 0.5f;
    Plugin* plugin = nullptr;        // the track's plugin, when it plays one
    Plugin* lastPlugin = nullptr;    // the one before, still ringing out
    SamplerPool sampler;
    ClipPool clips;
    TrackFx fx;
    Smoothed gain, pan;
    std::array<std::uint32_t, 128> live{};   // the voice each held key started
    float peak = 0.f;
  };

  void apply(const ZkCommand& command) noexcept;
  void fire(const Timed& t, std::uint64_t now) noexcept;
  void startNote(Track& tr, int track, int note, float vel, std::uint32_t id, bool scheduled) noexcept;
  void releaseVoice(Track& tr, std::uint32_t id) noexcept;
  void killLive(Track& tr) noexcept;
  void renderSegment(float* left, float* right, int frames) noexcept;
  void meter(const float* left, const float* right, int frames) noexcept;
  void setMasterFilter(float v) noexcept;

  // The scheduler: a binary heap on (frame, seq), fixed size.
  bool schedule(Timed t) noexcept;
  void heapUp(std::size_t i) noexcept;
  void heapDown(std::size_t i) noexcept;
  Timed heapPop() noexcept;

  const double sampleRate_;
  const std::uint64_t clockEvery_;   // frames between clock events (~10ms)

  std::mutex sendLock_;              // between senders only
  Spsc<ZkCommand, 8192> commands_;
  Spsc<ZkEvent, 1024> events_;

  std::array<Track, ZK_TRACKS> tracks_;
  double bpm_ = 120.0;

  static constexpr std::size_t kHeap = 16384;
  std::array<Timed, kHeap> heap_{};
  std::size_t heapSize_ = 0;
  std::uint64_t seq_ = 0;
  std::uint32_t nextId_ = 0;

  // The master stage.
  Compressor comp_;
  Smoothed lpHz_, hpHz_, outGain_, clickGain_;
  BiquadCoefs lp_, hp_;
  BiquadState lpL_, lpR_, hpL_, hpR_;
  Clicks clicks_;
  float trackL_[kMaxBlock] = {}, trackR_[kMaxBlock] = {};
  float masterL_[kMaxBlock] = {}, masterR_[kMaxBlock] = {}, musicL_[kMaxBlock] = {}, musicR_[kMaxBlock] = {};
  float click_[kMaxBlock] = {};

  // The clock, published for other threads (a seqlock).
  std::uint64_t frame_ = 0;
  std::atomic<std::uint32_t> clockSeq_{0};
  std::atomic<std::uint64_t> clockFrame_{0};
  std::atomic<double> clockHost_{0.0};

  std::uint64_t nextClock_ = 0;
  float peakL_ = 0.f, peakR_ = 0.f;
  std::uint32_t dropped_ = 0;
  std::array<const ZkSamples*, 64> retired_{};   // waiting to be given back (the event queue was full)
  int retiredCount_ = 0;
};

}  // namespace zk
