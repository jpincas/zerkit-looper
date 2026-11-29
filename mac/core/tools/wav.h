// Minimal WAV writing for the offline renderer.
#pragma once

#include <string>
#include <vector>

namespace zk {

// Stereo 32-bit float WAV. False if the file couldn't be written.
bool writeWav(const std::string& path, const std::vector<float>& left, const std::vector<float>& right, int sampleRate);

}  // namespace zk
