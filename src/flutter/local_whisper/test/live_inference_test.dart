import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_whisper_flutter/src/audio_chunks.dart';
import 'package:local_whisper_flutter/src/live_decoder.dart';
import 'package:local_whisper_flutter/src/live_options.dart';
import 'package:local_whisper_flutter/src/model_store.dart';
import 'package:local_whisper_flutter/src/models.dart';

void main() {
  final root = Platform.environment['LOCAL_WHISPER_LIVE_FIXTURES'];
  for (final (pack, id, beam) in [
    ('zip', ModelStore.streamingId, false),
    ('zip', ModelStore.streamingId, true),
    ('parakeet', LiveOptions.parakeet, false),
    ('qwen', LiveOptions.qwen, false),
  ]) {
    test(
      '$pack live inference, beam=$beam',
      () async {
        final audio = await readPcmWav('$root/zip/0.wav');
        final lib = Platform.environment['LOCAL_WHISPER_SHERPA_LIB'];
        if (Platform.isWindows && lib != null) {
          DynamicLibrary.open('$lib/onnxruntime.dll');
        }
        expect(audio.sampleRate, liveRate);
        final decoder = LiveDecoder();
        addTearDown(decoder.close);
        final config = LiveOptions(modelId: id, beam: beam);
        await decoder.open(
          config,
          '$root/$pack',
          nativeLibraryDir: Platform.environment['LOCAL_WHISPER_SHERPA_LIB'],
        );
        final pcm = Uint8List.view(
          audio.samples.buffer,
          audio.samples.offsetInBytes,
          audio.samples.lengthInBytes,
        );
        final cues = <LiveCue>[];
        var partial = false;
        for (var i = 0; i < pcm.length; i += 6400) {
          final update = await decoder.accept(
            Uint8List.sublistView(pcm, i, (i + 6400).clamp(0, pcm.length)),
          );
          cues.addAll(update.cues);
          partial |= update.partial.isNotEmpty;
        }
        final end = await decoder.accept(Uint8List(0), flush: true);
        cues.addAll(end.cues);
        final text = liveExport(cues, 'txt').toLowerCase();
        expect(partial, isTrue);
        expect(text, contains('after early nightfall'));
        expect(text, contains('yellow lamps'));
        expect(text, contains('quarter of the brothels'));
        expect(end.elapsedMs, pcm.length ~/ 32);
        expect(end.partial, isEmpty);
        final silence = await decoder.accept(Uint8List(48000), flush: true);
        expect(silence.cues, isEmpty);
        if (id == LiveOptions.parakeet) {
          // Reuse the worker after pause, then cross a window boundary with
          // no silence added between the two copies of the recording.
          final continued = <LiveCue>[];
          for (var repeat = 0; repeat < 2; repeat++) {
            final update = await decoder.accept(pcm, behind: true);
            continued.addAll(update.cues);
          }
          final finalUpdate = await decoder.accept(Uint8List(0), flush: true);
          continued.addAll(finalUpdate.cues);
          expect(continued.length, greaterThanOrEqualTo(2));
          expect(
            continued.first.startMs,
            greaterThanOrEqualTo(silence.elapsedMs),
          );
          for (var i = 1; i < continued.length; i++) {
            expect(
              continued[i].startMs,
              greaterThanOrEqualTo(continued[i - 1].endMs),
            );
          }
          expect(finalUpdate.elapsedMs, (pcm.length * 3 + 48000) ~/ 32);
        }
        final processor = Platform.environment['LOCAL_WHISPER_AUDIO_TEST'];
        if (processor != null && !beam) {
          await _checkProcessing(decoder, audio.samples, processor);
        }
      },
      skip: root == null
          ? 'Set LOCAL_WHISPER_LIVE_FIXTURES for real model tests.'
          : false,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

// Run the exact native capture processor before the real recognition worker.
Future<void> _checkProcessing(
  LiveDecoder decoder,
  Int16List speech,
  String processor,
) async {
  final dir = await Directory.systemTemp.createTemp('live-audio-');
  addTearDown(() => dir.delete(recursive: true));
  final input = File('${dir.path}/input.pcm');
  final output = File('${dir.path}/output.pcm');
  for (final condition in ['fan', 'speech', 'mixed']) {
    final random = math.Random(71);
    final samples = Int16List(80000 + speech.length);
    for (var i = 0; i < samples.length; i++) {
      final x = 2 * math.pi * i / liveRate;
      final fan =
          720 * math.sin(60 * x) +
          350 * math.sin(120 * x) +
          140 * math.sin(230 * x) +
          220 * (random.nextDouble() - .5);
      final j = i - 48000;
      final word = j >= 0 && j < speech.length ? speech[j] : 0;
      samples[i] = switch (condition) {
        'fan' => fan.round(),
        'speech' => word,
        _ => (.65 * word + fan).round(),
      };
    }
    await input.writeAsBytes(samples.buffer.asUint8List());
    final result = await Process.run(processor, [input.path, output.path]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final pcm = await output.readAsBytes();
    expect(pcm.length, samples.lengthInBytes);
    final rows = result.stdout.toString().trim().split('\n');
    expect(rows.length, (pcm.length + 3199) ~/ 3200);
    final cues = <LiveCue>[];
    for (final (i, row) in rows.indexed) {
      final update = await decoder.accept(
        Uint8List.sublistView(
          pcm,
          i * 3200,
          math.min((i + 1) * 3200, pcm.length),
        ),
        speech: row.trim().endsWith(',1'),
        behind: true,
        flush: i == rows.length - 1,
      );
      cues.addAll(update.cues);
      if (condition == 'fan') expect(update.partial, isEmpty);
    }
    final text = liveExport(cues, 'txt').toLowerCase();
    if (condition == 'fan') {
      expect(cues, isEmpty);
    } else {
      expect(text, contains('yellow lamps'), reason: condition);
      expect(text, contains('nightfall'), reason: condition);
    }
  }
}
