import 'dart:ffi';
import 'dart:io';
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
      },
      skip: root == null
          ? 'Set LOCAL_WHISPER_LIVE_FIXTURES for real model tests.'
          : false,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
