import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show Int16List;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'audio_chunks.dart';
import 'audio_processing.dart';
import 'live_decoder.dart';
import 'live_options.dart';
import 'models.dart';
import 'openai_live_decoder.dart';
import 'remote_engine.dart';
import 'setup_service.dart';

enum LivePhase { idle, loading, listening, draining, paused, finished }

class LiveSession extends ChangeNotifier {
  LiveSession({
    required this.save,
    required this.permission,
    RemoteKeyStore? keys,
    LiveDecoder Function()? decoder,
  }) : keys = keys ?? RemoteKeyStore(NativeSetupService()),
       _createDecoder = decoder;
  static const channel = MethodChannel('local_whisper/live');
  final Future<void> Function(TranscriptEntry) save;
  final Future<bool> Function() permission;
  final RemoteKeyStore keys;
  final LiveDecoder Function()? _createDecoder;
  LiveOptions? _cloud;
  LiveDecoder? _decoder;
  LivePhase phase = LivePhase.idle;
  bool get active => phase != LivePhase.idle && phase != LivePhase.finished;
  bool _disposed = false;
  bool _pause = false;
  final cues = <LiveCue>[];
  String partial = '';
  int elapsedMs = 0, lagMs = 0;
  String? error, saveError;
  late DateTime _created;
  String get _entryId => 'live-${_created.microsecondsSinceEpoch}';
  late String _name, _locale;
  RandomAccessFile? _audio;
  File? audioFile;
  double level = 0;
  AudioMeter? meter;
  late Map<String, Object> _captureSettings;

  void _update() {
    if (!_disposed) notifyListeners();
  }

  void forget({String? id}) {
    if (active || _disposed) return;
    if (id != null && (cues.isEmpty || id != _entryId)) return;
    cues.clear();
    partial = '';
    elapsedMs = lagMs = 0;
    saveError = error = null;
    phase = LivePhase.idle;
    unawaited(_deleteAudio());
    _update();
  }

  Future<void> start(LocalModel? model, LiveOptions options) async {
    if (active || _disposed) return;
    phase = LivePhase.loading;
    error = null;
    _update();
    try {
      if (!options.openAI &&
          (model == null ||
              model.id != options.modelId ||
              !LiveOptions.ids.contains(model.id) ||
              model.state != ModelInstallState.installed ||
              model.localPath?.isNotEmpty != true)) {
        throw const LocalWhisperException('Download the selected model first.');
      }
      if (!await permission()) {
        throw const LocalWhisperException(
          'Allow microphone access in Android Settings to use Live.',
        );
      }
      if (_disposed) return;
      final decoder = _decoder =
          _createDecoder?.call() ??
          (options.openAI ? OpenAILiveDecoder(keys) : LiveDecoder());
      await decoder.open(options, options.openAI ? '' : model!.localPath!);
      if (_disposed) return;
      _captureSettings = {
        'openAI': options.openAI,
        'processing': (await AudioProcessing.load()).native(
          retainAudio: options.retainAudio,
        ),
      };
      if (_disposed) return;
      await channel.invokeMethod<void>('start', _captureSettings);
      if (_disposed) {
        await channel.invokeMethod<void>('discard');
        return;
      }
      cues.clear();
      partial = '';
      elapsedMs = lagMs = 0;
      saveError = null;
      _created = DateTime.now().toUtc();
      _cloud = options.openAI ? options : null;
      _name = options.openAI ? LiveOptions.openAIModel : model!.name;
      _locale = options.locale;
      await _deleteAudio();
      if (options.retainAudio) {
        final dir = await getTemporaryDirectory();
        final file = File(
          '${dir.path}/live-${_created.millisecondsSinceEpoch}.wav',
        );
        _audio = await file.open(mode: FileMode.write);
        audioFile = file;
        await _audio!.writeFrom(Uint8List(44));
      }
      if (_disposed) {
        await _deleteAudio();
        return;
      }
      _listen();
    } catch (e) {
      await _failed(e);
    }
  }

  Future<void> resume() async {
    if (phase != LivePhase.paused || _disposed) return;
    phase = LivePhase.loading;
    _update();
    try {
      if (!await permission()) {
        throw const LocalWhisperException(
          'Microphone access is required to resume.',
        );
      }
      if (_disposed) return;
      if (_cloud case final options?) {
        await _decoder!.open(options, '');
        if (_disposed) return;
      }
      await channel.invokeMethod<void>('start', _captureSettings);
      if (_disposed) {
        await channel.invokeMethod<void>('discard');
        return;
      }
      _listen();
    } catch (e) {
      await _failed(e);
    }
  }

  void _listen() {
    meter = null;
    _pause = false;
    phase = LivePhase.listening;
    _update();
    unawaited(_pump());
  }

  Future<void> stop({bool pause = false}) async {
    if (phase == LivePhase.paused && !pause) {
      phase = LivePhase.draining;
      _update();
      await _finish();
      return;
    }
    if (phase != LivePhase.listening) return;
    _pause = pause;
    phase = LivePhase.draining;
    _update();
    try {
      await channel.invokeMethod<void>('stop');
    } catch (e) {
      await _failed(e);
    }
  }

  Future<void> _pump() async {
    try {
      while (!_disposed && _decoder != null) {
        final data = await channel.invokeMapMethod<String, dynamic>('read');
        if (_disposed || _decoder == null) return;
        final bytes = data!['audio'] as Uint8List;
        final done = data['done'] == true;
        lagMs = (data['pending'] as int) ~/ 32;
        if (data['stopping'] == true && phase == LivePhase.listening) {
          phase = LivePhase.draining;
          _update();
        }
        if (bytes.isNotEmpty || done || _cloud != null) {
          if (bytes.isNotEmpty) {
            final readings = data['meter'];
            meter = readings is Map ? AudioMeter.fromMap(readings) : null;
            await _audio?.writeFrom((data['original'] as Uint8List?) ?? bytes);
          }
          final update = await _decoder!.accept(
            bytes,
            speech: meter?.speech,
            flush: done,
            behind: lagMs > 1200,
          );
          if (_disposed || _decoder == null) return;
          elapsedMs = update.elapsedMs;
          partial = update.partial;
          cues.addAll(update.cues);
          if (update.error case final message?) {
            throw LocalWhisperException(message);
          }
          final samples = ByteData.sublistView(bytes);
          var peak = 0;
          for (var i = 0; i + 1 < bytes.length; i += 16) {
            peak = math.max(peak, samples.getInt16(i, Endian.little).abs());
          }
          level = math.sqrt(peak / 32768);
          _update();
          if (update.cues.isNotEmpty && !done) await checkpoint();
        }
        if (done) {
          error = data['error'] as String?;
          if (_pause && error == null) {
            await checkpoint();
            phase = LivePhase.paused;
            level = 0;
            _update();
          } else {
            await _finish();
          }
          return;
        }
        if (lagMs == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 85));
        }
      }
    } catch (e) {
      if (!_disposed && _decoder != null) await _failed(e);
    }
  }

  Future<void> checkpoint() async {
    if (cues.isEmpty) return;
    final text = liveExport(cues, 'txt');
    try {
      await save(
        TranscriptEntry(
          id: _entryId,
          createdAt: _created,
          rawText: text,
          finalText: text,
          modeName: 'Live',
          localeId: _locale,
          duration: elapsedMs / 1000,
          engine: _name,
          onDevice: _cloud == null,
          host: _cloud == null ? null : OpenAILiveDecoder.endpoint.host,
          liveCues: List.of(cues),
        ),
      );
      saveError = null;
    } catch (_) {
      saveError = 'Could not save to History. Copy or export before leaving.';
    }
    _update();
  }

  Future<void> _failed(Object reason) async {
    error = switch (reason) {
      LocalWhisperException e => e.message,
      PlatformException e => e.message ?? 'Microphone unavailable.',
      FileSystemException _ =>
        'Audio could not be saved. Check available space.',
      _ => 'Live stopped unexpectedly. Try again.',
    };
    try {
      await channel.invokeMethod<void>('discard');
    } catch (_) {}
    if (phase == LivePhase.loading && _audio == null) {
      _decoder?.close();
      _decoder = null;
      phase = LivePhase.finished;
      _update();
    } else {
      await _finish();
    }
  }

  Future<void> _finish() async {
    phase = LivePhase.draining;
    _decoder?.close();
    _decoder = null;
    level = 0;
    lagMs = 0;
    _update();
    await checkpoint();
    final audio = _audio;
    _audio = null;
    if (audio != null) {
      try {
        final size = (await audio.length()) - 44;
        if (size > 0xffffffff - 36) throw const FileSystemException();
        final header = encodePcmWav(Int16List(0), liveRate);
        ByteData.sublistView(header)
          ..setUint32(4, size + 36, Endian.little)
          ..setUint32(40, size, Endian.little);
        await audio.setPosition(0);
        await audio.writeFrom(header);
        await audio.close();
      } catch (_) {
        try {
          await audio.close();
        } catch (_) {}
        await _deleteAudio();
        error =
            'Could not finish the WAV file. The transcript is still available.';
      }
    }
    phase = LivePhase.finished;
    _update();
  }

  Future<void> _deleteAudio() async {
    final file = audioFile;
    audioFile = null;
    try {
      await _audio?.close();
    } catch (_) {}
    _audio = null;
    try {
      await file?.delete();
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    if (active) {
      unawaited(channel.invokeMethod<void>('discard').catchError((_) {}));
    }
    _decoder?.close();
    _decoder = null;
    unawaited(_deleteAudio());
    super.dispose();
  }
}

Future<bool> exportLive(
  List<LiveCue> cues,
  String format, {
  File? audio,
}) async {
  final dir = await getTemporaryDirectory();
  final file =
      audio ??
      File('${dir.path}/live-${DateTime.now().millisecondsSinceEpoch}.$format');
  try {
    if (audio == null) {
      await file.writeAsString(liveExport(cues, format), flush: true);
    }
    return await LiveSession.channel.invokeMethod<bool>('export', {
          'path': file.path,
        }) ==
        true;
  } finally {
    if (audio == null && await file.exists()) await file.delete();
  }
}
