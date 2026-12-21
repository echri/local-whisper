import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'live_options.dart';
import 'model_store.dart';
import 'models.dart';
import 'sherpa_speech_service.dart';

const liveRate = 16000;

class LiveUpdate {
  const LiveUpdate(this.cues, this.partial, this.elapsedMs, {this.error});
  final String? error;
  final List<LiveCue> cues;
  final String partial;
  final int elapsedMs;
}

/// The capture pump waits for each reply before pulling another batch. This
/// keeps the isolate mailbox bounded even on devices slower than real time.
class LiveDecoder {
  final _reply = ReceivePort();
  late final _messages = StreamIterator<dynamic>(_reply);
  SendPort? _commands;
  Isolate? _worker;
  bool _closed = false;

  Future<void> open(
    LiveOptions options,
    String path, {
    String? nativeLibraryDir,
  }) async {
    _worker = await Isolate.spawn(
      _decodeMain,
      [_reply.sendPort, options, path, nativeLibraryDir],
      onExit: _reply.sendPort,
      onError: _reply.sendPort,
      debugName: 'live-asr',
    );
    if (_closed) {
      _worker?.kill();
      return;
    }
    final message = await _next();
    if (message is! SendPort) {
      throw const LocalWhisperException(
        'Cannot load this model. Check its files or try fewer CPU threads.',
      );
    }
    _commands = message;
  }

  Future<Object?> _next() async {
    if (!await _messages.moveNext() ||
        _messages.current == null ||
        _messages.current is List) {
      throw const LocalWhisperException(
        'The speech worker stopped. Close other apps and try again.',
      );
    }
    if (_messages.current is LocalWhisperException) {
      throw _messages.current as LocalWhisperException;
    }
    return _messages.current;
  }

  Future<LiveUpdate> accept(
    Uint8List pcm, {
    bool flush = false,
    bool behind = false,
    bool? speech,
  }) async {
    if (_closed || _commands == null) {
      throw const LocalWhisperException('The speech worker is unavailable.');
    }
    _commands!.send((pcm, flush, behind, speech));
    return (await _next()) as LiveUpdate;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _commands?.send(null);
    if (_commands == null) _worker?.kill();
    _reply.close();
  }
}

@pragma('vm:entry-point')
Future<void> _decodeMain(List<Object?> args) async {
  final reply = args[0] as SendPort;
  final options = args[1] as LiveOptions;
  final path = args[2] as String;
  final inbox = ReceivePort();
  _Engine? engine;
  try {
    sherpa.initBindings(args[3] as String?);
    engine = options.streaming
        ? _Streaming(options, path)
        : _Windows(options, path);
    reply.send(inbox.sendPort);
    await for (final message in inbox) {
      if (message == null) break;
      final (bytes, flush, behind, speech) =
          message as (Uint8List, bool, bool, bool?);
      reply.send(engine.process(bytes, flush, behind, speech));
    }
  } catch (error) {
    reply.send(
      error is LocalWhisperException
          ? error
          : const LocalWhisperException(
              'Local recognition failed. Check the installed model or reduce the window size.',
            ),
    );
  } finally {
    engine?.close();
    inbox.close();
  }
}

abstract class _Engine {
  int cursor = 0;
  int start = 0;
  String partial = '';
  final cues = <LiveCue>[];
  int get ms => cursor ~/ 16;
  void commit() {
    if (partial.trim().isNotEmpty && ms > start) {
      cues.add(LiveCue(start, ms, partial.trim()));
    }
    partial = '';
    start = ms;
  }

  LiveUpdate process(Uint8List bytes, bool flush, bool behind, bool? speech) {
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < bytes.length; i += 3200) {
      final frame = Float32List(math.min(3200, bytes.length - i) ~/ 2);
      for (var j = 0; j < frame.length; j++) {
        frame[j] = data.getInt16(i + 2 * j, Endian.little) / 32768;
      }
      cursor += frame.length;
      feed(frame, behind || i + 3200 < bytes.length || flush, speech);
    }
    if (flush) finish();
    final update = LiveUpdate(List.of(cues), partial, ms);
    cues.clear();
    return update;
  }

  void feed(Float32List samples, bool skipPreview, bool? detected);
  void finish();
  void close();
}

class _Streaming extends _Engine {
  _Streaming(LiveOptions options, String path)
    : threshold = math.pow(10, options[LiveParam.threshold] / 10) {
    final files = ModelStore.streamingFiles
        .map((file) => '$path/$file')
        .toList();
    recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: files[0],
            decoder: files[1],
            joiner: files[2],
          ),
          tokens: files[3],
          numThreads: options[LiveParam.threads],
          debug: false,
        ),
        decodingMethod: options.beam ? 'modified_beam_search' : 'greedy_search',
        maxActivePaths: options[LiveParam.paths],
        rule1MinTrailingSilence: options[LiveParam.idle].toDouble(),
        rule2MinTrailingSilence: options[LiveParam.endpoint] / 1000,
        rule3MinUtteranceLength: options[LiveParam.phrase].toDouble(),
      ),
    );
    stream = recognizer.createStream();
  }
  late final sherpa.OnlineRecognizer recognizer;
  late sherpa.OnlineStream stream;
  final num threshold;
  bool hasSpeech = false;

  void _decode() {
    while (recognizer.isReady(stream)) {
      recognizer.decode(stream);
    }
    partial = hasSpeech ? recognizer.getResult(stream).text.trim() : '';
  }

  @override
  void feed(Float32List samples, bool skipPreview, bool? detected) {
    if (!hasSpeech) {
      final energy = samples.fold<double>(0, (sum, x) => sum + x * x);
      hasSpeech = detected != false && energy > threshold * samples.length;
    }
    stream.acceptWaveform(samples: samples, sampleRate: liveRate);
    _decode();
    if (recognizer.isEndpoint(stream)) {
      commit();
      recognizer.reset(stream);
      hasSpeech = false;
    }
  }

  @override
  void finish() {
    // Supply right context for the last incomplete encoder chunk.
    stream.acceptWaveform(
      samples: Float32List(liveRate ~/ 2),
      sampleRate: liveRate,
    );
    stream.inputFinished();
    _decode();
    commit();
    hasSpeech = false;
    stream.free();
    stream = recognizer.createStream();
  }

  @override
  void close() {
    stream.free();
    recognizer.free();
  }
}

class _Windows extends _Engine {
  _Windows(this.options, String path)
    : recognizer = sherpa.OfflineRecognizer(
        offlineRecognizerConfig(
          model: options.modelId,
          modelPath: path,
          threads: options[LiveParam.threads],
          maxNewTokens: options[LiveParam.tokens],
        ),
      );
  final LiveOptions options;
  final sherpa.OfflineRecognizer recognizer;
  late final threshold = math.pow(10, options[LiveParam.threshold] / 10);
  late final buffer = Float32List(options[LiveParam.window] * liveRate);
  int length = 0, quiet = 0, sincePreview = 0;
  bool speech = false;
  String previous = '';
  @override
  void feed(Float32List samples, bool skipPreview, bool? detected) {
    double energy = 0;
    for (final x in samples) {
      energy += x * x;
    }
    final voiced = detected != false && energy > threshold * samples.length;
    if (voiced) {
      speech = true;
      quiet = 0;
    } else {
      quiet += samples.length;
    }
    var offset = 0;
    while (offset < samples.length) {
      final count = math.min(buffer.length - length, samples.length - offset);
      buffer.setRange(length, length + count, samples, offset);
      length += count;
      offset += count;
      sincePreview += count;
      if (length == buffer.length) {
        _finalize(keepTail: voiced || quiet < options[LiveParam.quiet] * 16);
        speech = voiced && offset < samples.length;
      }
    }
    if (quiet >= options[LiveParam.quiet] * 16) {
      if (speech) {
        _finalize(keepTail: false);
      } else {
        // Keep a short lead-in so quiet initial consonants are not cut off.
        _tail(3200);
        start = math.max(0, ms - length ~/ 16);
        previous = '';
      }
    } else if (speech &&
        !skipPreview &&
        sincePreview >= options[LiveParam.preview] * liveRate) {
      partial = _text();
      sincePreview = 0;
    }
  }

  String _text() {
    if (!speech || length < 1600) return '';
    final stream = recognizer.createStream();
    try {
      final language = TranscriptionLanguage.byId(options.locale).englishName;
      if (language != null) stream.setOption(key: 'language', value: language);
      stream.acceptWaveform(
        samples: Float32List.sublistView(buffer, 0, length),
        sampleRate: liveRate,
      );
      recognizer.decode(stream);
      return withoutOverlap(previous, recognizer.getResult(stream).text.trim());
    } finally {
      stream.free();
    }
  }

  void _tail(int count) {
    final keep = math.min(count, length);
    buffer.setRange(0, keep, buffer, length - keep);
    length = keep;
  }

  void _finalize({required bool keepTail}) {
    partial = _text();
    final overlap = keepTail ? options[LiveParam.overlap] * 16 : 0;
    previous = overlap > 0 ? partial : '';
    commit();
    _tail(overlap);
    sincePreview = 0;
    quiet = 0;
    speech = false;
  }

  @override
  void finish() => _finalize(keepTail: false);
  @override
  void close() => recognizer.free();
}
