import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum AudioPreset {
  original('Original'),
  quiet('Quiet room'),
  balanced('Balanced'),
  noisy('Noisy room'),
  distant('Distant speaker'),
  custom('Custom');

  const AudioPreset(this.label);
  final String label;
}

enum GainParam {
  maxGain('Maximum gain', 1, 40, 24),
  initialGain('Initial gain', 0, 20, 6),
  gainSpeed('Adjustment speed', 1, 20, 6, 'dB/s'),
  headroom('Headroom', 3, 15, 6),
  noiseLimit('Maximum output noise', -70, -30, -50, 'dBFS'),
  manualGain('Manual gain', -12, 30, 0);

  const GainParam(
    this.label,
    this.min,
    this.max,
    this.fallback, [
    this.unit = 'dB',
  ]);
  final String label, unit;
  final int min, max, fallback;
}

class AudioProcessing {
  const AudioProcessing({
    this.preset = AudioPreset.balanced,
    this.suppression = 2,
    this.highPass = true,
    this.automatic = true,
    this.vad = true,
    this.values = const {},
    this.originalWav = false,
  });

  static const key = 'audio_processing_v1';
  static const strengths = ['Off', 'Low', 'Moderate', 'High', 'Very high'];
  final AudioPreset preset;
  final int suppression;
  final bool highPass, automatic, vad, originalWav;
  final Map<GainParam, int> values;
  bool get enabled => preset != AudioPreset.original;

  int operator [](GainParam p) {
    final bound = p == GainParam.initialGain
        ? this[GainParam.maxGain].clamp(p.min, p.max)
        : p.max;
    return (values[p] ?? p.fallback).clamp(p.min, bound);
  }

  AudioProcessing select(AudioPreset choice) => choice == AudioPreset.custom
      ? customize()
      : AudioProcessing(
          preset: choice,
          originalWav: originalWav,
          suppression: switch (choice) {
            AudioPreset.quiet => 1,
            AudioPreset.noisy => 3,
            _ => 2,
          },
          values: switch (choice) {
            AudioPreset.quiet => const {
              GainParam.maxGain: 16,
              GainParam.initialGain: 3,
            },
            AudioPreset.noisy => const {
              GainParam.maxGain: 18,
              GainParam.noiseLimit: -55,
            },
            AudioPreset.distant => const {
              GainParam.maxGain: 32,
              GainParam.initialGain: 9,
              GainParam.noiseLimit: -45,
            },
            _ => const {},
          },
        );

  AudioProcessing customize({
    int? suppression,
    bool? highPass,
    bool? automatic,
    bool? vad,
    GainParam? parameter,
    int? value,
    bool? originalWav,
  }) => AudioProcessing(
    preset: originalWav == null ? AudioPreset.custom : preset,
    suppression: suppression ?? this.suppression,
    highPass: highPass ?? this.highPass,
    automatic: automatic ?? this.automatic,
    vad: vad ?? this.vad,
    originalWav: originalWav ?? this.originalWav,
    values: {...values, ?parameter: value!},
  );

  Map<String, Object> native({bool retainAudio = false}) => {
    'enabled': enabled,
    'suppression': suppression.clamp(0, strengths.length - 1),
    'highPass': highPass,
    'automatic': automatic,
    'vad': vad,
    'originalWav': retainAudio && originalWav,
    for (final p in GainParam.values) p.name: this[p],
  };

  static Future<AudioProcessing> load() async {
    const fallback = AudioProcessing();
    final raw = (await SharedPreferences.getInstance()).get(key);
    if (raw is! String) return fallback;
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return fallback;
      final preset = AudioPreset.values.firstWhere(
        (p) => p.name == data['preset'],
        orElse: () => AudioPreset.balanced,
      );
      final choice = AudioProcessing(originalWav: data['originalWav'] == true);
      if (preset != AudioPreset.custom) return choice.select(preset);
      return AudioProcessing(
        preset: preset,
        originalWav: choice.originalWav,
        suppression: data['suppression'] is int
            ? (data['suppression'] as int).clamp(0, strengths.length - 1)
            : 2,
        highPass: data['highPass'] != false,
        automatic: data['automatic'] != false,
        vad: data['vad'] != false,
        values: {
          for (final p in GainParam.values)
            if (data[p.name] is int) p: data[p.name] as int,
        },
      );
    } on FormatException {
      return fallback;
    }
  }

  Future<bool> save() async =>
      (await SharedPreferences.getInstance()).setString(
        key,
        jsonEncode({...native(retainAudio: true), 'preset': preset.name}),
      );
}

class AudioMeter {
  AudioMeter.fromMap(Map data)
    : input = (data['input'] as num).toDouble(),
      output = (data['output'] as num).toDouble(),
      gain = (data['gain'] as num).toDouble(),
      noise = (data['noise'] as num?)?.toDouble(),
      speech = data['speech'] as bool?;

  final double input, output, gain;
  final double? noise;
  final bool? speech;
}
