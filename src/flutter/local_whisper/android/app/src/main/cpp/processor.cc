#include "processor.h"
#include "noise.h"
#include <algorithm>
#include <cmath>
#include "api/environment.h"
#include "audio_processing/audio_buffer.h"
#include "audio_processing/agc2/input_volume_controller.h"
#include "audio_processing/agc2/vad_wrapper.h"
#include "audio_processing/gain_controller2.h"

namespace {
using Config = webrtc::AudioProcessing::Config::GainController2;
Config gainConfig(const Options& o) {
  Config c;
  c.enabled = true;
  c.fixed_digital.gain_db = o.automatic ? 0 : std::max(0, o.manualGain);
  auto& a = c.adaptive_digital;
  a.enabled = o.automatic;
  a.max_gain_db = o.maxGain;
  a.initial_gain_db = std::min(o.initialGain, o.maxGain);
  a.max_gain_change_db_per_second = o.gainSpeed;
  a.max_output_noise_level_dbfs = o.noiseLimit;
  a.headroom_db = o.headroom;
  return c;
}

float db(double sum, int samples) {
  return 10 * std::log10(std::max(1.e-10, sum / samples / (32768.0 * 32768.0)));
}
}  // namespace

struct Processor::State {
  explicit State(const Options& o)
      : high_pass(o.highPass),
        trim(o.automatic ? 1 : std::pow(10.0, std::min(0, o.manualGain) / 20.0)),
        gain(env, gainConfig(o), webrtc::InputVolumeController::Config{},
             16000, 1, true) {
    if (o.suppression) noise = std::make_unique<NoiseFilter>(o.suppression);
    // AGC2's internal VAD is private. This detector drives the transcript gate
    // independently, even when the user selects fixed gain.
    if (o.detectSpeech) vad = std::make_unique<webrtc::VoiceActivityDetectorWrapper>(
        gain.GetCpuFeatures(), 16000);
  }

  // Two-pole Butterworth high-pass at 80 Hz, 16 kHz mono.
  float filter(float x) {
    const double y = 0.97803048 * x + z1;
    z1 = -1.95606096 * x + 1.95557824 * y + z2;
    z2 = 0.97803048 * x - 0.95654368 * y;
    return static_cast<float>(y);
  }
  const bool high_pass;
  const float trim;
  double z1 = 0, z2 = 0;
  float background = -100;
  bool have_background = false;
  int hangover = 0;
  webrtc::Environment env;
  webrtc::AudioBuffer buffer{16000, 1, 16000, 1, 16000};
  webrtc::GainController2 gain;
  std::unique_ptr<NoiseFilter> noise;
  std::unique_ptr<webrtc::VoiceActivityDetectorWrapper> vad;
};

Processor::Processor(const Options& options) : state_(std::make_unique<State>(options)) {}
Processor::~Processor() = default;

Meter Processor::process(int16_t* data, int samples) {
  auto& s = *state_;
  double input = 0, filtered = 0, output = 0;
  int voiced = 0;
  for (int offset = 0; offset < samples; offset += 160) {
    const int n = std::min(160, samples - offset);
    float* frame = s.buffer.channels()[0];
    for (int i = 0; i < 160; ++i) {
      const float x = i < n ? data[offset + i] : 0;
      input += x * x;
      frame[i] = s.high_pass ? s.filter(x) : x;
    }
    if (s.noise) s.noise->process(frame);
    for (int i = 0; i < n; ++i) {
      filtered += frame[i] * frame[i];
      frame[i] *= s.trim;
    }
    s.gain.Process(false, &s.buffer);
    if (s.vad && s.vad->Analyze(s.buffer.view()) >= 0.6f) ++voiced;
    for (int i = 0; i < n; ++i) {
      auto sample = static_cast<int16_t>(std::lround(std::clamp(frame[i], -32768.f, 32767.f)));
      data[offset + i] = sample;
      output += static_cast<double>(sample) * sample;
    }
  }
  // Require two positive 10 ms votes per normal packet and keep trailing
  // consonants. The app retains its own lead-in and end-of-phrase settings.
  if (voiced >= (samples > 160 ? 2 : 1)) s.hangover = 3200;
  const bool voice = s.hangover > 0;
  s.hangover = std::max(0, s.hangover - samples);
  const float out = db(output, samples);
  if (s.vad && !voice) {
    s.background = s.have_background ? 0.9f * s.background + 0.1f * out : out;
    s.have_background = true;
  }
  return {db(input, samples), out, out - db(filtered, samples), s.background, voice};
}
