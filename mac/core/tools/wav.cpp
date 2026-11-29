#include "wav.h"

#include <cstdint>
#include <cstdio>
#include <cstring>

namespace zk {

namespace {

void le(std::FILE* f, std::uint32_t v, int bytes) {
  for (int i = 0; i < bytes; ++i) std::fputc(static_cast<int>((v >> (8 * i)) & 0xFF), f);
}

}  // namespace

bool writeWav(const std::string& path, const std::vector<float>& left, const std::vector<float>& right, int sampleRate) {
  if (left.size() != right.size()) return false;
  std::FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) return false;

  const auto frames = static_cast<std::uint32_t>(left.size());
  const std::uint32_t data = frames * 2 * 4;
  std::fwrite("RIFF", 1, 4, f);
  le(f, 4 + (8 + 16) + (8 + 4) + (8 + data), 4);
  std::fwrite("WAVE", 1, 4, f);
  std::fwrite("fmt ", 1, 4, f);
  le(f, 16, 4);
  le(f, 3, 2);                                       // IEEE float
  le(f, 2, 2);                                       // channels
  le(f, static_cast<std::uint32_t>(sampleRate), 4);
  le(f, static_cast<std::uint32_t>(sampleRate) * 8, 4);   // bytes per second
  le(f, 8, 2);                                       // bytes per frame
  le(f, 32, 2);                                      // bits per sample
  std::fwrite("fact", 1, 4, f);
  le(f, 4, 4);
  le(f, frames, 4);
  std::fwrite("data", 1, 4, f);
  le(f, data, 4);
  for (std::uint32_t i = 0; i < frames; ++i) {
    std::uint32_t l, r;
    std::memcpy(&l, &left[i], 4);
    std::memcpy(&r, &right[i], 4);
    le(f, l, 4);
    le(f, r, 4);
  }
  return std::fclose(f) == 0;
}

}  // namespace zk
