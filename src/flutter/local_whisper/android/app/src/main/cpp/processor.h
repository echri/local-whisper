#pragma once
#include <cstdint>
#include <memory>

struct Options {
  int suppression = 2;
  bool highPass = true;
  bool automatic = true;
  bool detectSpeech = true;
  int maxGain = 24;
  int initialGain = 6;
  int gainSpeed = 6;
  int noiseLimit = -50;
  int headroom = 6;
  int manualGain = 0;
};

struct Meter {
  float inputDb;
  float outputDb;
  float gainDb;
  float noiseDb;
  bool voice;
};

class Processor {
 public:
  explicit Processor(const Options& options);
  ~Processor();
  // 16 kHz mono PCM16. Capture supplies 100 ms packets, plus a short tail.
  Meter process(int16_t* data, int samples);
 private:
  struct State;
  std::unique_ptr<State> state_;
};
