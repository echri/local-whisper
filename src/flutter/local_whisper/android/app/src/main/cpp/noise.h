#pragma once
#include <memory>

class NoiseFilter {
 public:
  explicit NoiseFilter(int strength);
  ~NoiseFilter();
  void process(float* frame);
 private:
  struct State;
  std::unique_ptr<State> state_;
};
