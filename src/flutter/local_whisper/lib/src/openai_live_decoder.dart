import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'live_decoder.dart';
import 'live_options.dart';
import 'models.dart';
import 'remote_engine.dart';

/// This connection is independent of the configurable Record server.
class OpenAILiveDecoder implements LiveDecoder {
  OpenAILiveDecoder(this.keys, {this.connect = _connect});
  final RemoteKeyStore keys;
  final Future<WebSocket> Function(String url, Map<String, String> headers)
  connect;
  static const url = 'wss://api.openai.com/v1/realtime?intent=transcription';
  static Future<WebSocket> _connect(String url, Map<String, String> headers) =>
      WebSocket.connect(
        url,
        headers: headers,
        compression: CompressionOptions.compressionOff,
      );
  static final endpoint = resolveEndpoint(RemotePreset.byId('openai').address);

  _Transcription? _session;
  int _offsetMs = 0;
  bool _closed = false;

  @override
  Future<void> open(
    LiveOptions options,
    String path, {
    String? nativeLibraryDir,
  }) async {
    if (!options.openAI || _closed) {
      throw const LocalWhisperException('Select OpenAI on the Live tab first.');
    }
    final invalid = options.hintError;
    if (invalid != null) throw LocalWhisperException(invalid);
    String? key;
    try {
      key = await keys.read(endpoint);
    } catch (_) {
      throw const LocalWhisperException(
        'Unlock your phone to access the OpenAI API key.',
      );
    }
    if (key == null) {
      throw const LocalWhisperException(
        'Add your OpenAI API key before starting Live.',
      );
    }
    if (_closed) return;
    final session = _session = _Transcription(options, _offsetMs);
    try {
      final socket =
          await connect(url, {HttpHeaders.authorizationHeader: 'Bearer $key'})
              .then((socket) {
                if (session.closed) unawaited(socket.close());
                return socket;
              })
              .timeout(const Duration(seconds: 12));
      if (session.closed) return;
      await session.start(socket);
    } on LocalWhisperException {
      close();
      rethrow;
    } catch (error) {
      close();
      final status = error is WebSocketException ? error.httpStatusCode : null;
      throw LocalWhisperException(switch (status) {
        401 => 'OpenAI rejected the API key. Replace it and try again.',
        403 => 'This API project cannot use OpenAI live transcription.',
        429 => 'OpenAI limit reached. Check API billing and usage limits.',
        _ =>
          'Could not connect to OpenAI. Check your connection and API access.',
      });
    }
  }

  @override
  Future<LiveUpdate> accept(
    Uint8List pcm, {
    bool flush = false,
    bool behind = false,
    bool? speech,
  }) async {
    final session = _session!;
    final result = await session.process(pcm, flush, speech);
    if (flush) {
      // Pause releases the connection. Resume starts a fresh session with the
      // same recording timeline and re-reads the key from secure storage.
      _offsetMs = result.elapsedMs;
      session.close();
      _session = null;
    }
    return result;
  }

  @override
  void close() {
    _closed = true;
    _session?.close();
    _session = null;
  }
}

class _Turn {
  _Turn(this.start, this.end);
  final int start, end;
  final done = Completer<void>();
  String? id;
  Timer? timeout;
  void finish() {
    timeout?.cancel();
    if (!done.isCompleted) done.complete();
  }
}

class _Text {
  final draft = StringBuffer();
  String? finalText;
}

/// The server can emit deltas before acknowledging a commit and can complete
/// turns out of order. Associate text by item ID and publish in capture order.
class _Transcription {
  _Transcription(this.options, this.offsetMs);
  final LiveOptions options;
  final int offsetMs;
  final _ready = Completer<void>();
  final _turns = Queue<_Turn>();
  final _text = <String, _Text>{};
  final _lead = Queue<Uint8List>();
  late final _threshold = math.pow(10, options[LiveParam.cloudThreshold] / 10);
  WebSocket? _socket;
  StreamSubscription<dynamic>? _events;
  String? _error;
  bool closed = false;
  int _samples = 0, _sent = 0, _quiet = 0;
  int get _ms => offsetMs + _samples ~/ 16;

  Future<void> start(WebSocket socket) async {
    _socket = socket;
    socket.pingInterval = const Duration(seconds: 10);
    _events = socket.listen(
      _event,
      onError: (_) => _fail(),
      onDone: () => _fail(),
    );
    _send({
      'type': 'session.update',
      'session': {
        'type': 'transcription',
        'audio': {
          'input': {
            'format': {'type': 'audio/pcm', 'rate': 24000},
            'turn_detection': null,
            'transcription': {
              'model': LiveOptions.openAIModel,
              'delay': options.delay,
              if (options.languageCodes.isNotEmpty)
                'languages': options.languageCodes,
              if (options.prompt.trim().isNotEmpty)
                'prompt': options.prompt.trim(),
              if (options.keywordList.isNotEmpty)
                'keywords': options.keywordList,
            },
          },
        },
      },
    });
    await _ready.future.timeout(const Duration(seconds: 12));
    if (_error != null) throw LocalWhisperException(_error!);
  }

  void _send(Map<String, Object?> message) {
    if (_error != null || closed) return;
    try {
      _socket!.add(jsonEncode(message));
    } catch (_) {
      _fail();
    }
  }

  void _fail([String? message]) {
    if (closed || _error != null) return;
    _error =
        message ??
        'OpenAI disconnected. Check your connection and start again.';
    if (!_ready.isCompleted) _ready.complete();
    for (final turn in _turns) {
      turn.finish();
    }
  }

  void _event(dynamic raw) {
    if (closed || _error != null) return;
    try {
      final event = jsonDecode(raw as String) as Map<String, dynamic>;
      final id = event['item_id'] as String?;
      switch (event['type']) {
        case 'session.updated':
          if (!_ready.isCompleted) _ready.complete();
        case 'error':
        case 'conversation.item.input_audio_transcription.failed':
          // Never display server text. It may contain audio hints or a key.
          final details = event['error'] as Map?;
          _fail(switch (details?['code'] ?? details?['type']) {
            'invalid_api_key' =>
              'OpenAI rejected the API key. Replace it and try again.',
            'insufficient_quota' || 'rate_limit_exceeded' =>
              'OpenAI limit reached. Check API billing and usage limits.',
            'model_not_found' =>
              'This API project cannot access gpt-live-transcribe.',
            _ =>
              _ready.isCompleted
                  ? 'OpenAI could not transcribe this phrase. Check API access and try again.'
                  : 'OpenAI rejected the Live settings. Check language codes, hints and model access.',
          });
        case 'input_audio_buffer.committed':
          final turn = _turns.firstWhere((t) => t.id == null);
          turn.id = id!;
          if (_text[id]?.finalText != null) turn.finish();
        case 'conversation.item.input_audio_transcription.delta':
          (_text[id!] ??= _Text()).draft.write(event['delta'] as String);
        case 'conversation.item.input_audio_transcription.completed':
          (_text[id!] ??= _Text()).finalText = event['transcript'] as String;
          for (final turn in _turns) {
            if (turn.id == id) turn.finish();
          }
      }
    } catch (_) {
      _fail('OpenAI returned an unreadable transcription event.');
    }
  }

  void _append(Uint8List pcm) {
    _sent += pcm.length ~/ 2;
    _send({
      'type': 'input_audio_buffer.append',
      'audio': base64Encode(_resample(pcm)),
    });
  }

  // Android captures mono PCM16 at 16 kHz. Interpolate three samples for each
  // input pair, retaining the previous sample across packet boundaries.
  int? _last;
  bool _odd = false;
  Uint8List _resample(Uint8List pcm) {
    final source = ByteData.sublistView(pcm);
    final result = ByteData((pcm.length ~/ 2 * 3 + 1) ~/ 2 * 2);
    var pos = 0;
    for (var i = 0; i < pcm.length; i += 2) {
      final x = source.getInt16(i, Endian.little);
      final last = _last ?? x;
      if (_odd) {
        result.setInt16(pos, ((2 * last + x) / 3).round(), Endian.little);
        pos += 2;
        result.setInt16(pos, x, Endian.little);
      } else {
        result.setInt16(pos, ((last + 2 * x) / 3).round(), Endian.little);
      }
      pos += 2;
      _last = x;
      _odd = !_odd;
    }
    return result.buffer.asUint8List(0, pos);
  }

  void _commit() {
    if (_sent == 0 || _error != null) return;
    final turn = _Turn(offsetMs + (_samples - _sent) ~/ 16, _ms);
    _turns.add(turn);
    turn.timeout = Timer(
      const Duration(seconds: 20),
      () => _fail('Timed out waiting for the final OpenAI transcript.'),
    );
    // A stop can cut a frame short. Pad the audio, never the timestamp.
    if (_sent < 1600) _append(Uint8List((1600 - _sent) * 2));
    _send({'type': 'input_audio_buffer.commit'});
    _sent = _quiet = 0;
    _last = null;
    _odd = false;
  }

  void _frame(Uint8List pcm, bool? detected) {
    final data = ByteData.sublistView(pcm);
    final count = pcm.length ~/ 2;
    _samples += count;
    var energy = 0.0;
    for (var i = 0; i < pcm.length; i += 2) {
      final x = data.getInt16(i, Endian.little) / 32768;
      energy += x * x;
    }
    final speech = detected != false && energy > _threshold * count;
    if (!speech && _sent == 0) {
      _lead.add(pcm);
      if (_lead.length > 2) _lead.removeFirst();
      return;
    }
    while (_lead.isNotEmpty) {
      _append(_lead.removeFirst());
    }
    _append(pcm);
    _quiet = speech ? 0 : _quiet + count;
    if (_quiet >= options[LiveParam.cloudQuiet] * 16 ||
        _sent >= options[LiveParam.cloudPhrase] * liveRate) {
      _commit();
    }
  }

  Future<LiveUpdate> process(Uint8List pcm, bool flush, bool? speech) async {
    for (var i = 0; i < pcm.length && _error == null; i += 3200) {
      _frame(
        Uint8List.sublistView(pcm, i, math.min(i + 3200, pcm.length)),
        speech,
      );
    }
    if (flush && _error == null) {
      _commit();
      await Future.wait(_turns.map((turn) => turn.done.future));
    }
    final cues = <LiveCue>[];
    while (_turns.isNotEmpty && _turns.first.done.isCompleted) {
      final turn = _turns.removeFirst();
      final text = _text.remove(turn.id)?.finalText?.trim();
      if (text != null && text.isNotEmpty) {
        cues.add(LiveCue(turn.start, turn.end, text));
      }
    }
    final partial = _text.values
        .map((t) => t.finalText ?? t.draft.toString())
        .join(' ')
        .trim();
    return LiveUpdate(cues, partial, _ms, error: _error);
  }

  void close() {
    if (closed) return;
    _fail();
    closed = true;
    unawaited(_events?.cancel());
    unawaited(_socket?.close());
  }
}
