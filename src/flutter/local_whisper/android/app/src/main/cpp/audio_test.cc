#include "processor.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <random>

int selfTest() {
  Processor balanced(Options{});
  std::array<int16_t, 1600> block{};
  for (int i = 0; i < 20; ++i) {
    const Meter m = balanced.process(block.data(), block.size());
    if (m.voice || !std::isfinite(m.gainDb) || m.outputDb > -95) return 1;
  }
  Processor room(Options{});
  std::minstd_rand rng(71);
  std::normal_distribution<float> hiss(0, 65);
  double reduction = 0;
  int triggered = 0;
  for (int i = 0; i < 80; ++i) {
    for (int j = 0; j < 1600; ++j) {
      const double t = 6.28318530718 * (i * 1600 + j) / 16000;
      block[j] = std::lround(720 * std::sin(60 * t) + 350 * std::sin(120 * t)
                            + 140 * std::sin(230 * t) + hiss(rng));
    }
    const auto m = room.process(block.data(), block.size());
    if (i >= 30) reduction += m.inputDb - m.outputDb;
    triggered += m.voice;
  }
  std::printf("Fan attenuation %.2f dB, speech packets %d/80\n", reduction / 50, triggered);
  if (reduction / 50 < 8 || triggered) return 3;

  Options fixed{0, false, false, false};
  fixed.manualGain = -6;
  Processor quiet(fixed);
  block.fill(2000);
  const auto tail = quiet.process(block.data(), 1537);
  if (std::abs(tail.gainDb + 6) > .1 || tail.voice || block[1537] != 2000) return 4;
  fixed.manualGain = 30;
  Processor loud(fixed);
  block.fill(16000);
  const auto limited = loud.process(block.data(), block.size());
  if (limited.outputDb > 0 || limited.outputDb < -6 ||
      *std::min_element(block.begin(), block.end()) < 0) return 5;
  return 0;
}

// Optional input and output files are mono 16 kHz little-endian PCM16.
int main(int argc, char** argv) {
  if (argc < 3) return selfTest();
  Processor balanced(Options{});
  std::array<int16_t, 1600> block{};
  std::ifstream input(argv[1], std::ios::binary);
  std::ofstream output(argv[2], std::ios::binary);
  if (!input || !output) return 2;
  int packet = 0;
  while (input.read(reinterpret_cast<char*>(block.data()), sizeof(block)) || input.gcount()) {
    const int n = static_cast<int>(input.gcount()) / 2;
    const auto m = balanced.process(block.data(), n);
    std::printf("%d,%.2f,%.2f,%.2f,%.2f,%d\n", packet++, m.inputDb, m.outputDb,
                m.gainDb, m.noiseDb, static_cast<int>(m.voice));
    output.write(reinterpret_cast<char*>(block.data()), n * 2);
  }
  return !output || !packet;
}
