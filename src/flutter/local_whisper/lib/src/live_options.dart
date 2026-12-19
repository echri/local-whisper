import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'model_store.dart';
import 'models.dart';

enum LiveParam {
  threads('CPU threads', 1, 6, 2),
  window('Window length', 5, 16, 8, 's'),
  overlap('Overlap', 0, 1500, 600, 'ms', 100),
  preview('Preview interval', 1, 4, 2, 's'),
  quiet('Pause to finish a phrase', 300, 2000, 700, 'ms', 100),
  threshold('Speech threshold', -65, -25, -48, 'dBFS'),
  tokens('Maximum new tokens', 32, 200, 200, '', 8),
  endpoint('Silence after speech', 300, 2000, 1000, 'ms', 100),
  idle('Reset after silence', 2, 6, 3, 's'),
  phrase('Maximum phrase length', 5, 60, 20, 's', 5),
  paths('Beam width', 2, 8, 4),
  cloudQuiet('Pause to finish a phrase', 300, 2000, 700, 'ms', 100),
  cloudThreshold('Speech threshold', -65, -25, -48, 'dBFS'),
  cloudPhrase('Maximum phrase length', 5, 60, 20, 's', 5),
  font('Caption size', 14, 36, 21, 'sp');

  const LiveParam(
    this.label,
    this.min,
    this.max,
    this.initial, [
    this.unit = '',
    this.step = 1,
  ]);
  final String label;
  final int min, max, initial, step;
  final String unit;
  int normalize(Object? value) {
    if (value is! int) return initial;
    return min + ((value.clamp(min, max) - min) ~/ step) * step;
  }
}

class LiveOptions {
  const LiveOptions({
    this.modelId = parakeet,
    String? windowModel,
    this.values = const {},
    this.beam = false,
    this.retainAudio = false,
    this.follow = true,
    this.language = 'auto',
    this.openAI = false,
    this.delay = 'low',
    this.languages = '',
    this.prompt = '',
    this.keywords = '',
  }) : windowModel = modelId == ModelStore.streamingId
           ? windowModel ?? parakeet
           : modelId;
  static const parakeet = 'parakeet_tdt_v3_sherpa';
  static const qwen = 'qwen3_asr_sherpa';
  static const ids = [parakeet, qwen, ModelStore.streamingId];
  static const delays = ['minimal', 'low', 'medium', 'high', 'xhigh'];
  static const openAIModel = 'gpt-live-transcribe';
  static const _key = 'live.options.v1';
  final String modelId, windowModel, language;
  final Map<LiveParam, int> values;
  final bool beam, retainAudio, follow;
  final bool openAI;
  final String delay, languages, prompt, keywords;
  List<String> get languageCodes => _hints(languages.toLowerCase());
  List<String> get keywordList => _hints(keywords);
  static List<String> _hints(String raw) => raw
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList();

  String? get hintError {
    if (languageCodes.any(
      (s) => !RegExp(r'^(?:[a-z]{2,3}|zh-(?:cn|hk|tw))$').hasMatch(s),
    )) {
      return 'Use comma-separated language codes such as en, es, zh-tw.';
    }
    if (keywords.contains(RegExp(r'[<>\r\n]'))) {
      return 'Enter keywords on one line without angle brackets.';
    }
    return null;
  }

  bool get streaming => modelId == ModelStore.streamingId;
  int operator [](LiveParam p) => p.normalize(values[p]);
  String get locale => openAI
      ? 'auto'
      : streaming
      ? 'en-US'
      : modelId == qwen
      ? language
      : 'auto';

  LiveOptions copyWith({
    String? modelId,
    String? language,
    bool? openAI,
    String? delay,
    String? languages,
    String? prompt,
    String? keywords,
    bool? beam,
    bool? retainAudio,
    bool? follow,
    LiveParam? param,
    int? value,
  }) => LiveOptions(
    modelId: modelId ?? this.modelId,
    windowModel: windowModel,
    language: language ?? this.language,
    openAI: openAI ?? this.openAI,
    delay: delay ?? this.delay,
    languages: languages ?? this.languages,
    prompt: prompt ?? this.prompt,
    keywords: keywords ?? this.keywords,
    beam: beam ?? this.beam,
    retainAudio: retainAudio ?? this.retainAudio,
    follow: follow ?? this.follow,
    values: {...values, ?param: param.normalize(value)},
  );

  static Future<LiveOptions> load(String preferred) async {
    final fallback = LiveOptions(
      modelId: ids.contains(preferred) ? preferred : parakeet,
    );
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return fallback;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final language = data['language'];
      return LiveOptions(
        windowModel: data['windowModel'] == qwen ? qwen : parakeet,
        modelId: ids.contains(data['modelId'])
            ? data['modelId'] as String
            : fallback.modelId,
        language: language is String && TranscriptionLanguage.isKnown(language)
            ? language
            : 'auto',
        beam: data['beam'] == true,
        openAI: data['openAI'] == true,
        delay: delays.contains(data['delay']) ? data['delay'] as String : 'low',
        languages: data['languages'] as String? ?? '',
        prompt: data['prompt'] as String? ?? '',
        keywords: data['keywords'] as String? ?? '',
        retainAudio: data['retainAudio'] == true,
        follow: data['follow'] != false,
        values: {
          for (final p in LiveParam.values) p: p.normalize(data[p.name]),
        },
      );
    } catch (_) {
      return fallback;
    }
  }

  Future<void> save() async {
    final ok = await (await SharedPreferences.getInstance()).setString(
      _key,
      jsonEncode({
        'modelId': modelId,
        'windowModel': windowModel,
        'language': language,
        'beam': beam,
        'openAI': openAI,
        'delay': delay,
        'languages': languages,
        'prompt': prompt,
        'keywords': keywords,
        'retainAudio': retainAudio,
        'follow': follow,
        for (final p in LiveParam.values) p.name: this[p],
      }),
    );
    if (!ok) {
      throw const LocalWhisperException('Live settings could not be saved.');
    }
  }
}

String liveTime(int ms, {bool srt = false}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final seconds = ms ~/ 1000;
  final hours = seconds ~/ 3600;
  final time = '${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}';
  final clock = hours > 0 || srt ? '${two(hours)}:$time' : time;
  return srt ? '$clock,${(ms % 1000).toString().padLeft(3, '0')}' : clock;
}

String liveExport(List<LiveCue> cues, String format) {
  return [
    for (final (i, cue) in cues.indexed)
      switch (format) {
        'srt' =>
          '${i + 1}\n${liveTime(cue.startMs, srt: true)} --> ${liveTime(cue.endMs, srt: true)}\n${cue.text}',
        'md' => '**${liveTime(cue.startMs)}**  \n${cue.text}',
        _ => cue.text,
      },
  ].join('\n\n');
}

/// Only compare adjacent overlapping windows. A repeated phrase after a
/// pause is intentional and must never be removed.
String withoutOverlap(String previous, String next) {
  if (previous.isEmpty || next.isEmpty) return next;
  final a = previous.split(RegExp(r'\s+'));
  final b = next.split(RegExp(r'\s+'));
  String key(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
  for (
    var n = [a.length, b.length, 10].reduce((x, y) => x < y ? x : y);
    n > 0;
    n--
  ) {
    final suffix = key(a.skip(a.length - n).join(' '));
    if (suffix.isNotEmpty && suffix == key(b.take(n).join(' '))) {
      return b.skip(n).join(' ');
    }
  }
  if (RegExp(r'[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]').hasMatch(next)) {
    for (int n = 12; n > 0; n--) {
      if (next.length >= n && previous.endsWith(next.substring(0, n))) {
        return next.substring(n).trimLeft();
      }
    }
  }
  return next;
}
