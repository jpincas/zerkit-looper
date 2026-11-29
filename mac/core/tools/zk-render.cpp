// Offline renderer: plays a script of timed commands through the core, the way the Mac app's
// audio thread would, and writes what came out to a WAV. For hearing and testing the core
// without a Mac.
//
//   zk-render [--rate 48000] [--block 128] script.txt out.wav     (script "-" reads stdin)
//
// Script, one command per line (# starts a comment), times in seconds:
//   0.0  on 0 60 0.8     note on: track, note, velocity 0-1
//   0.5  off 0 60        note off: track, note
//   1.0  gain 0.5        master gain
//   1.0  alloff          release everything
//   2.0  end             length of the render (default: last command + 1s)
//
// Rendering goes in device-sized blocks, split exactly at each command's sample, so commands
// land sample-accurately.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#include "wav.h"
#include "zerkit.h"

namespace {

struct Timed {
  long frame;
  ZkCommand command;
};

int usage() {
  std::fprintf(stderr, "usage: zk-render [--rate HZ] [--block FRAMES] script.txt|- out.wav\n");
  return 2;
}

bool parse(std::istream& in, int rate, std::vector<Timed>& out, long& endFrame) {
  std::string line;
  int lineNo = 0;
  endFrame = -1;
  while (std::getline(in, line)) {
    ++lineNo;
    if (auto hash = line.find('#'); hash != std::string::npos) line.erase(hash);
    std::istringstream ss(line);
    double t;
    std::string op;
    if (!(ss >> t)) continue;   // blank line
    if (!(ss >> op) || t < 0) {
      std::fprintf(stderr, "line %d: expected <seconds> <command>\n", lineNo);
      return false;
    }
    const long frame = std::lround(t * rate);
    ZkCommand c{};
    bool ok = true;
    if (op == "on") { c.type = ZK_CMD_NOTE_ON; ok = static_cast<bool>(ss >> c.track >> c.note >> c.value); }
    else if (op == "off") { c.type = ZK_CMD_NOTE_OFF; ok = static_cast<bool>(ss >> c.track >> c.note); }
    else if (op == "gain") { c.type = ZK_CMD_MASTER_GAIN; ok = static_cast<bool>(ss >> c.value); }
    else if (op == "alloff") { c.type = ZK_CMD_ALL_OFF; }
    else if (op == "end") { endFrame = frame; continue; }
    else { std::fprintf(stderr, "line %d: unknown command '%s'\n", lineNo, op.c_str()); return false; }
    if (!ok) { std::fprintf(stderr, "line %d: missing arguments for '%s'\n", lineNo, op.c_str()); return false; }
    out.push_back({frame, c});
  }
  std::stable_sort(out.begin(), out.end(), [](const Timed& a, const Timed& b) { return a.frame < b.frame; });
  if (endFrame < 0) endFrame = (out.empty() ? 0 : out.back().frame) + rate;
  return true;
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

  std::vector<Timed> script;
  long endFrame = 0;
  bool parsed;
  if (files[0] == "-") parsed = parse(std::cin, rate, script, endFrame);
  else {
    std::ifstream f(files[0]);
    if (!f) { std::fprintf(stderr, "can't read %s\n", files[0].c_str()); return 1; }
    parsed = parse(f, rate, script, endFrame);
  }
  if (!parsed) return 1;

  ZkCore* core = zk_core_create(rate);
  if (!core) { std::fprintf(stderr, "bad sample rate %d\n", rate); return 1; }

  std::vector<float> left(static_cast<std::size_t>(endFrame)), right(static_cast<std::size_t>(endFrame));
  std::size_t next = 0;
  long frame = 0, clocks = 0, dropped = 0;
  float peak = 0.f;
  while (frame < endFrame) {
    while (next < script.size() && script[next].frame <= frame) zk_core_send(core, &script[next++].command);
    long n = std::min<long>(block, endFrame - frame);
    if (next < script.size()) n = std::min(n, script[next].frame - frame);
    zk_core_render(core, &left[static_cast<std::size_t>(frame)], &right[static_cast<std::size_t>(frame)], static_cast<int32_t>(n));
    frame += n;
    for (ZkEvent e; zk_core_poll(core, &e);) {
      ++clocks;
      dropped += e.dropped;
      peak = std::max({peak, e.peak_l, e.peak_r});
    }
  }
  zk_core_destroy(core);

  if (!zk::writeWav(files[1], left, right, rate)) { std::fprintf(stderr, "can't write %s\n", files[1].c_str()); return 1; }
  std::printf("%s: %.3fs at %d Hz, %zu commands, peak %.3f (%.1f dBFS), %ld clock events, %ld dropped\n", files[1].c_str(),
              static_cast<double>(endFrame) / rate, rate, script.size(), static_cast<double>(peak),
              peak > 0 ? 20.0 * std::log10(static_cast<double>(peak)) : -INFINITY, clocks, dropped);
  return 0;
}
