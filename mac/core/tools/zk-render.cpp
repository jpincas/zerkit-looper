// Offline renderer: plays a script of timed commands through the core, the way the Mac app's
// audio thread would, and writes what came out to a WAV. For hearing and testing the core
// without a Mac.
//
//   zk-render [--rate 48000] [--block 128] script.txt out.wav     (script "-" reads stdin)
//
// Script, one command per line (# starts a comment), times in seconds:
//   0.0  synth 0              track 0 plays the synth (its own instance)
//   0.0  param 0 41 0.3       a synth parameter on track 0's synth (zerkit.h has the indexes)
//   0.0  sine 1 69            track 1 plays a sampled sine, recorded at note 69
//   0.0  raw 2 piano.raw 60   track 2 plays a sample: raw 32-bit float stereo at the render rate
//                             (ffmpeg -i x.flac -f f32le -ac 2 -ar 48000 x.raw), root note 60
//   0.0  kit 3 piano.raw 36   track 3: a kit with that sample on note 36
//   0.0  fx 0 35 1            an FX parameter on track 0 (pedal p: p*5 + 0 on, 1 mix, 2-4 controls)
//   0.0  on 0 60 100          live note on: track, note, velocity 0-127
//   0.5  off 0 60             live note off
//   0.0  play 0 64 100 0.25   a note from a loop: track, note, velocity, length in seconds
//   0.0  click 1              a metronome click (1 = the bar's first beat)
//   0.0  tempo 120 | gain 0 0.8 | pan 0 -0.5 | master 1 | filter 0.3 | clicklevel 0.5 | cancel | alloff
//   2.0  end                  length of the render (default: last command + 2s)
//
// Rendering goes in device-sized blocks, split exactly at each command's sample.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "wav.h"
#include "zerkit.h"

namespace {

struct Line {
  long frame;
  std::string op;
  std::vector<std::string> args;
  int lineNo;
};

int usage() {
  std::fprintf(stderr, "usage: zk-render [--rate HZ] [--block FRAMES] script.txt|- out.wav\n");
  return 2;
}

double num(const Line& l, std::size_t i) {
  if (i >= l.args.size()) {
    std::fprintf(stderr, "line %d: '%s' needs more arguments\n", l.lineNo, l.op.c_str());
    std::exit(1);
  }
  return std::atof(l.args[i].c_str());
}

ZkSamples* loadRaw(const std::string& path, int rate, int root, int lo, int hi) {
  std::ifstream f(path, std::ios::binary);
  if (!f) { std::fprintf(stderr, "can't read %s\n", path.c_str()); std::exit(1); }
  f.seekg(0, std::ios::end);
  const auto bytes = static_cast<std::size_t>(f.tellg());
  f.seekg(0);
  std::vector<float> data(bytes / sizeof(float));
  f.read(reinterpret_cast<char*>(data.data()), static_cast<std::streamsize>(data.size() * sizeof(float)));
  const std::size_t frames = data.size() / 2;
  std::vector<float> l(frames), r(frames);
  for (std::size_t i = 0; i < frames; ++i) { l[i] = data[2 * i]; r[i] = data[2 * i + 1]; }
  ZkSamples* s = zk_samples_create(1);
  zk_samples_set_zone(s, 0, l.data(), r.data(), static_cast<int64_t>(frames), rate, root, lo, hi, 0, 127);
  return s;
}

}  // namespace

int main(int argc, char** argv) {
  int rate = 48000, block = 128;
  std::vector<std::string> files;
  for (int i = 1; i < argc; ++i) {
    const std::string a = argv[i];
    if ((a == "--rate" || a == "--block") && i + 1 < argc) (a == "--rate" ? rate : block) = std::atoi(argv[++i]);
    else if (a.size() > 1 && a[0] == '-' && a != "-") return usage();
    else files.push_back(a);
  }
  if (files.size() != 2 || block < 1) return usage();

  std::ifstream file;
  if (files[0] != "-") {
    file.open(files[0]);
    if (!file) { std::fprintf(stderr, "can't read %s\n", files[0].c_str()); return 1; }
  }
  std::istream& in = files[0] == "-" ? std::cin : file;
  std::vector<Line> script;
  long endFrame = -1;
  std::string text;
  for (int lineNo = 1; std::getline(in, text); ++lineNo) {
    if (auto hash = text.find('#'); hash != std::string::npos) text.erase(hash);
    std::istringstream ss(text);
    double t;
    Line l{0, "", {}, lineNo};
    if (!(ss >> t)) continue;
    if (!(ss >> l.op)) { std::fprintf(stderr, "line %d: expected <seconds> <command>\n", lineNo); return 1; }
    for (std::string w; ss >> w;) l.args.push_back(w);
    l.frame = std::lround(t * rate);
    if (l.op == "end") { endFrame = l.frame; continue; }
    script.push_back(l);
  }
  std::stable_sort(script.begin(), script.end(), [](const Line& a, const Line& b) { return a.frame < b.frame; });
  if (endFrame < 0) endFrame = (script.empty() ? 0 : script.back().frame) + 2 * rate;

  ZkCore* core = zk_core_create(rate);
  if (!core) { std::fprintf(stderr, "bad sample rate %d\n", rate); return 1; }
  std::map<int, ZkPlugin*> synths;
  std::vector<ZkSamples*> sets;

  auto send = [&](ZkCommand c) { zk_core_send(core, &c); };
  auto run = [&](const Line& l, long now) {
    const std::string& op = l.op;
    ZkCommand c{};
    if (op == "synth") {
      const int t = static_cast<int>(num(l, 0));
      if (!synths[t]) synths[t] = zk_plugin_create(ZK_PLUGIN_SYNTH, rate);
      c.type = ZK_CMD_SET_INSTRUMENT; c.track = t; c.a = ZK_INST_PLUGIN; c.ptr = synths[t];
    } else if (op == "param") {
      const int t = static_cast<int>(num(l, 0));
      if (!synths[t]) synths[t] = zk_plugin_create(ZK_PLUGIN_SYNTH, rate);
      c.type = ZK_CMD_PLUGIN_PARAM; c.ptr = synths[t]; c.a = static_cast<int>(num(l, 1)); c.value = static_cast<float>(num(l, 2));
    } else if (op == "sine") {
      const int root = static_cast<int>(num(l, 1));
      std::vector<float> s(static_cast<std::size_t>(rate * 2));
      for (std::size_t i = 0; i < s.size(); ++i) s[i] = 0.5f * static_cast<float>(std::sin(2 * M_PI * 440.0 * std::exp2((root - 69) / 12.0) * i / rate));
      ZkSamples* set = zk_samples_create(1);
      zk_samples_set_zone(set, 0, s.data(), nullptr, static_cast<int64_t>(s.size()), rate, root, 0, 127, 0, 127);
      sets.push_back(set);
      c.type = ZK_CMD_SET_INSTRUMENT; c.track = static_cast<int>(num(l, 0)); c.a = ZK_INST_SAMPLER; c.ptr = set; c.value = 0.5f;
    } else if (op == "raw" || op == "kit") {
      if (l.args.size() < 3) { std::fprintf(stderr, "line %d: %s <track> <file> <note>\n", l.lineNo, op.c_str()); std::exit(1); }
      const int note = static_cast<int>(num(l, 2));
      ZkSamples* set = op == "kit" ? loadRaw(l.args[1], rate, note, note, note) : loadRaw(l.args[1], rate, note, 0, 127);
      sets.push_back(set);
      c.type = ZK_CMD_SET_INSTRUMENT; c.track = static_cast<int>(num(l, 0)); c.a = op == "kit" ? ZK_INST_KIT : ZK_INST_SAMPLER; c.ptr = set; c.value = 0.7f;
    } else if (op == "fx") {
      c.type = ZK_CMD_FX_PARAM; c.track = static_cast<int>(num(l, 0)); c.a = static_cast<int>(num(l, 1)); c.value = static_cast<float>(num(l, 2));
    } else if (op == "on") {
      c.type = ZK_CMD_NOTE_ON; c.track = static_cast<int>(num(l, 0)); c.note = static_cast<int>(num(l, 1)); c.value = static_cast<float>(num(l, 2));
    } else if (op == "off") {
      c.type = ZK_CMD_NOTE_OFF; c.track = static_cast<int>(num(l, 0)); c.note = static_cast<int>(num(l, 1));
    } else if (op == "play") {
      c.type = ZK_CMD_PLAY_NOTE; c.track = static_cast<int>(num(l, 0)); c.note = static_cast<int>(num(l, 1)); c.value = static_cast<float>(num(l, 2));
      c.frame = static_cast<uint64_t>(now); c.frame2 = static_cast<uint64_t>(now + std::lround(num(l, 3) * rate));
    } else if (op == "click") {
      c.type = ZK_CMD_CLICK; c.a = static_cast<int>(num(l, 0)); c.frame = static_cast<uint64_t>(now);
    } else if (op == "tempo") { c.type = ZK_CMD_TEMPO; c.value = static_cast<float>(num(l, 0));
    } else if (op == "gain") { c.type = ZK_CMD_TRACK_GAIN; c.track = static_cast<int>(num(l, 0)); c.value = static_cast<float>(num(l, 1));
    } else if (op == "pan") { c.type = ZK_CMD_TRACK_PAN; c.track = static_cast<int>(num(l, 0)); c.value = static_cast<float>(num(l, 1));
    } else if (op == "master") { c.type = ZK_CMD_MASTER_GAIN; c.value = static_cast<float>(num(l, 0));
    } else if (op == "filter") { c.type = ZK_CMD_MASTER_FILTER; c.value = static_cast<float>(num(l, 0));
    } else if (op == "clicklevel") { c.type = ZK_CMD_CLICK_LEVEL; c.value = static_cast<float>(num(l, 0));
    } else if (op == "cancel") { c.type = ZK_CMD_CANCEL_SCHEDULED;
    } else if (op == "alloff") { c.type = ZK_CMD_ALL_OFF;
    } else {
      std::fprintf(stderr, "line %d: unknown command '%s'\n", l.lineNo, op.c_str());
      std::exit(1);
    }
    send(c);
  };

  std::vector<float> left(static_cast<std::size_t>(endFrame)), right(static_cast<std::size_t>(endFrame));
  std::size_t next = 0;
  long frame = 0, clocks = 0, dropped = 0;
  float peak = 0.f;
  while (frame < endFrame) {
    while (next < script.size() && script[next].frame <= frame) run(script[next++], frame);
    long n = std::min<long>(block, endFrame - frame);
    if (next < script.size()) n = std::min(n, script[next].frame - frame);
    zk_core_render(core, &left[static_cast<std::size_t>(frame)], &right[static_cast<std::size_t>(frame)], static_cast<int32_t>(n),
                   static_cast<double>(frame) / rate);
    frame += n;
    for (ZkEvent e; zk_core_poll(core, &e);) {
      if (e.type != ZK_EVT_CLOCK) continue;
      ++clocks;
      dropped += e.dropped;
      peak = std::max({peak, e.peak_l, e.peak_r});
    }
  }
  zk_core_destroy(core);
  for (auto& [t, p] : synths) zk_plugin_destroy(p);
  for (ZkSamples* s : sets) zk_samples_destroy(s);

  if (!zk::writeWav(files[1], left, right, rate)) { std::fprintf(stderr, "can't write %s\n", files[1].c_str()); return 1; }
  std::printf("%s: %.3fs at %d Hz, %zu commands, peak %.3f (%.1f dBFS), %ld clock events, %ld dropped\n", files[1].c_str(),
              static_cast<double>(endFrame) / rate, rate, script.size(), static_cast<double>(peak),
              peak > 0 ? 20.0 * std::log10(static_cast<double>(peak)) : -INFINITY, clocks, dropped);
  return 0;
}
