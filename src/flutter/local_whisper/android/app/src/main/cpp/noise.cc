#include "noise.h"
#include <algorithm>
#include "ns/noise_suppressor.h"

struct NoiseFilter::State {
  explicit State(int strength)
      : ns({static_cast<webrtc::NsConfig::SuppressionLevel>(strength - 1)}, 16000, 1) {}
  webrtc::AudioBuffer buffer{16000, 1, 16000, 1, 16000, 1};
  webrtc::NoiseSuppressor ns;
};

NoiseFilter::NoiseFilter(int strength) : state_(std::make_unique<State>(strength)) {}
NoiseFilter::~NoiseFilter() = default;

void NoiseFilter::process(float* frame) {
  auto& s = *state_;
  std::copy_n(frame, 160, s.buffer.channels()[0]);
  s.ns.Analyze(s.buffer);
  s.ns.Process(&s.buffer);
  std::copy_n(s.buffer.channels()[0], 160, frame);
}
