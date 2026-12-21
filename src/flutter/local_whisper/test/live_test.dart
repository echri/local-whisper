import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_whisper_flutter/src/app.dart';
import 'package:local_whisper_flutter/src/audio_chunks.dart';
import 'package:local_whisper_flutter/src/audio_processing.dart';
import 'package:local_whisper_flutter/src/history_store.dart';
import 'package:local_whisper_flutter/src/live_decoder.dart';
import 'package:local_whisper_flutter/src/live_options.dart';
import 'package:local_whisper_flutter/src/live_session.dart';
import 'package:local_whisper_flutter/src/model_store.dart';
import 'package:local_whisper_flutter/src/models.dart';
import 'package:local_whisper_flutter/src/remote_engine.dart';
import 'package:local_whisper_flutter/src/setup_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _installed = ModelStore.catalog
    .firstWhere((m) => m.id == LiveOptions.parakeet)
    .copyWith(state: ModelInstallState.installed, localPath: '/models/test');

class _Decoder implements LiveDecoder {
  int elapsed = 0;
  bool closed = false;
  int? firstSample;
  bool? detected;
  @override
  Future<void> open(
    LiveOptions options,
    String path, {
    String? nativeLibraryDir,
  }) async {
    expect(path, options.openAI ? '' : _installed.localPath);
  }

  @override
  Future<LiveUpdate> accept(
    Uint8List pcm, {
    bool flush = false,
    bool behind = false,
    bool? speech,
  }) async {
    expect(closed, isFalse);
    if (pcm.isNotEmpty) {
      firstSample ??= pcm.first;
      detected = speech;
    }
    elapsed += pcm.length ~/ 32;
    if (flush) {
      return LiveUpdate(
        [LiveCue(elapsed - 200, elapsed, 'phrase $elapsed')],
        '',
        elapsed,
      );
    }
    return LiveUpdate([], 'draft', elapsed);
  }

  @override
  void close() => closed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    messenger.setMockMethodCallHandler(LiveSession.channel, null);
    SharedPreferences.resetStatic();
  });

  test('bounds, mode, language and independent controls persist', () async {
    expect((await LiveOptions.load('remote')).modelId, LiveOptions.parakeet);
    final options =
        const LiveOptions(modelId: LiveOptions.qwen, language: 'en-GB')
            .copyWith(param: LiveParam.threads, value: 99)
            .copyWith(param: LiveParam.overlap, value: 735)
            .copyWith(param: LiveParam.endpoint, value: -1)
            .copyWith(
              modelId: ModelStore.streamingId,
              beam: true,
              retainAudio: true,
              follow: false,
            );
    await options.save();
    final loaded = await LiveOptions.load(LiveOptions.parakeet);
    expect(loaded.streaming, isTrue);
    expect(loaded.windowModel, LiveOptions.qwen);
    expect(loaded[LiveParam.threads], 6);
    expect(loaded[LiveParam.overlap], 700);
    expect(loaded[LiveParam.endpoint], 300);
    expect(loaded.locale, 'en-US');
    expect(loaded.copyWith(modelId: loaded.windowModel).locale, 'en-GB');
    expect(loaded.beam && loaded.retainAudio && !loaded.follow, isTrue);
    SharedPreferences.setMockInitialValues({'live.options.v1': 'corrupt'});
    expect(
      (await LiveOptions.load(LiveOptions.qwen)).modelId,
      LiveOptions.qwen,
    );
  });

  test('overlap removes shared words only at the adjoining ends', () {
    expect(withoutOverlap('Here we GO.', 'we go again'), 'again');
    expect(withoutOverlap('Good morning', 'Morning!'), '');
    expect(withoutOverlap('你好世界', '世界和平'), '和平');
    expect(withoutOverlap('one two', 'one three'), 'one three');
    expect(withoutOverlap('', 'repeat repeat'), 'repeat repeat');
  });

  test(
    'reopened History has one entry per session and exportable timestamps',
    () async {
      final root = await Directory.systemTemp.createTemp('live-history-');
      addTearDown(() => root.delete(recursive: true));
      final store = HistoryStore(directory: root);
      const cues = [
        LiveCue(125, 1000, 'One'),
        LiveCue(3601000, 3602050, 'Two'),
      ];
      TranscriptEntry entry(String id, List<LiveCue> lines) => TranscriptEntry(
        id: id,
        createdAt: DateTime.utc(2026),
        rawText: 'original',
        finalText: liveExport(lines, 'txt'),
        modeName: 'Live',
        localeId: 'auto',
        duration: 3602.05,
        liveCues: lines,
      );
      await store.saveHistory([entry('earlier', [])]);
      await Future.wait([
        store.saveLiveEntry(entry('session', cues.take(1).toList())),
        store.saveLiveEntry(entry('session', cues)),
      ]);
      final saved = await HistoryStore(directory: root).loadHistory();
      expect(saved.map((e) => e.id), ['session', 'earlier']);
      expect(saved.last.liveCues, isEmpty);
      expect(saved.first.finalText, 'One\n\nTwo');
      expect(saved.first.onDevice, isTrue);
      expect(
        liveExport(saved.first.liveCues, 'srt'),
        '1\n00:00:00,125 --> 00:00:01,000\nOne\n\n2\n01:00:01,000 --> 01:00:02,050\nTwo',
      );
      expect(
        liveExport(saved.first.liveCues, 'md'),
        contains('**01:00:01**  \nTwo'),
      );
    },
  );

  testWidgets(
    'Live drains audio on pause and notification stop, keeps one history ID',
    (tester) async {
      final saved = <TranscriptEntry>[];
      final decoder = _Decoder();
      var stops = 0, starts = 0;
      var stopping = false;
      messenger.setMockMethodCallHandler(LiveSession.channel, (call) async {
        switch (call.method) {
          case 'start':
            expect(
              call.arguments['processing'],
              const AudioProcessing().native(),
            );
            starts++;
            stopping = false;
          case 'stop':
            stops++;
            stopping = true;
          case 'read':
            return {
              'audio': Uint8List(3200),
              'meter': {
                'input': -31.2,
                'output': -23.8,
                'gain': 8.1,
                'noise': -51.7,
                'speech': true,
              },
              'pending': 0,
              'stopping': stopping,
              'done': stopping,
            };
          default:
            fail('Unexpected call ${call.method}');
        }
        return null;
      });
      final session = LiveSession(
        save: (entry) async => saved.add(entry),
        permission: () async => true,
        decoder: () => decoder,
      );
      addTearDown(session.dispose);
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LivePage(
              session: session,
              models: [_installed],
              preferred: _installed.id,
              blocked: false,
              progress: const {},
              errors: const {},
              onInstall: (_) {},
              onCancel: (_) {},
              onDiscard: (_) {},
              onRemove: (_) {},
              onCopy: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start listening'));
      await tester.pump();
      await tester.pump();
      expect(find.text('draft'), findsOneWidget);
      expect(saved, isEmpty);
      await tester.tap(find.text('Audio levels'));
      await tester.pump();
      expect(find.text('-31 dBFS'), findsOneWidget);
      expect(find.text('-24 dBFS'), findsOneWidget);
      expect(find.text('Speech'), findsOneWidget);
      expect(find.text('Noise ≈ -52 dBFS'), findsOneWidget);
      expect(find.text('Gain 8.1 dB'), findsOneWidget);
      await tester.tap(find.text('Pause'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      await tester.pump();
      expect(find.text('Resume'), findsOneWidget);
      expect(saved.single.finalText, 'phrase 200');
      expect(decoder.closed, isFalse);
      await tester.tap(find.text('Resume'));
      await tester.pump();
      await tester.pump();
      stopping =
          true; // Android notification, without touching the Flutter Stop button.
      await tester.pump(const Duration(milliseconds: 90));
      await tester.pumpAndSettle();
      expect(starts, 2);
      expect(stops, 1);
      expect(decoder.closed, isTrue);
      expect(saved.last.id, saved.first.id);
      expect(saved.last.finalText, 'phrase 200\n\nphrase 400');
      expect(find.byTooltip('Export live session'), findsOneWidget);
      session.forget(id: 'unrelated');
      expect(session.cues, hasLength(2));
      session.forget(id: saved.last.id);
      await tester.pump();
      expect(session.cues, isEmpty);
      expect(find.text('phrase 400'), findsNothing);
    },
  );

  test(
    'a microphone interruption preserves audio and allows a failed save to retry',
    () async {
      const provider = MethodChannel('plugins.flutter.io/path_provider');
      final root = await Directory.systemTemp.createTemp('live-wav-');
      addTearDown(() => root.delete(recursive: true));
      messenger.setMockMethodCallHandler(provider, (_) async => root.path);
      addTearDown(() => messenger.setMockMethodCallHandler(provider, null));
      final samples = Uint8List(6400)
        ..[0] = 1
        ..[6398] = 7;
      const profile = AudioProcessing(originalWav: true);
      await profile.save();
      final decoder = _Decoder();
      String? exported;
      messenger.setMockMethodCallHandler(LiveSession.channel, (call) async {
        switch (call.method) {
          case 'start':
            expect(
              call.arguments['processing'],
              profile.native(retainAudio: true),
            );
            return null;
          case 'read':
            return {
              'audio': Uint8List(6400)..[0] = 42,
              'original': samples,
              'meter': {
                'input': -35,
                'output': -24,
                'gain': 11,
                'speech': true,
              },
              'pending': 0,
              'stopping': true,
              'done': true,
              'error': 'Microphone interrupted',
            };
          case 'export':
            final file = File(call.arguments['path'] as String);
            exported = await file.readAsString();
            return true;
          default:
            fail('Unexpected call ${call.method}');
        }
      });
      var failSave = true;
      final session = LiveSession(
        permission: () async => true,
        decoder: () => decoder,
        save: (_) async {
          if (failSave) throw const FileSystemException();
        },
      );
      addTearDown(session.dispose);
      await session.start(_installed, const LiveOptions(retainAudio: true));
      for (var i = 0; i < 200 && session.active; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(session.phase, LivePhase.finished);
      expect(session.error, 'Microphone interrupted');
      expect(decoder.firstSample, 42);
      expect(decoder.detected, isTrue);
      expect(session.meter?.gain, 11);
      expect(session.saveError, contains('Could not save'));
      final file = session.audioFile!;
      final wav = await readPcmWav(file.path);
      expect(wav.sampleRate, liveRate);
      expect(wav.samples.length, 3200);
      expect(wav.samples.first, 1);
      expect(wav.samples.last, 7);
      failSave = false;
      await session.checkpoint();
      expect(session.saveError, isNull);
      expect(await exportLive(session.cues, 'srt'), isTrue);
      expect(exported, contains('00:00:00,000 --> 00:00:00,200'));
      expect(exported, contains('phrase 200'));
      session.forget();
      expect(session.audioFile, isNull);
    },
  );

  testWidgets(
    'OpenAI is visible on Live without a model and only starts on request',
    (tester) async {
      final saved = <TranscriptEntry>[];
      var starts = 0;
      messenger.setMockMethodCallHandler(LiveSession.channel, (call) async {
        switch (call.method) {
          case 'start':
            expect(call.arguments['openAI'], isTrue);
            expect(
              call.arguments['processing'],
              const AudioProcessing().native(),
            );
            starts++;
            return null;
          case 'read':
            return {
              'audio': Uint8List(6400),
              'pending': 0,
              'done': true,
              'stopping': true,
            };
          default:
            fail('Unexpected method ${call.method}');
        }
      });
      final session = LiveSession(
        permission: () async => true,
        decoder: _Decoder.new,
        save: (entry) async => saved.add(entry),
      );
      addTearDown(session.dispose);
      tester.view.physicalSize = const Size(360, 620);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LivePage(
              session: session,
              models: const [],
              preferred: LiveOptions.parakeet,
              blocked: false,
              progress: const {},
              errors: const {},
              onInstall: (_) => fail('No pack needed'),
              onCancel: (_) {},
              onDiscard: (_) {},
              onRemove: (_) {},
              onCopy: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('On device'), findsOneWidget);
      await tester.tap(find.text('OpenAI'));
      await tester.pumpAndSettle();
      expect(find.text('OpenAI Live Transcribe'), findsOneWidget);
      expect(find.textContaining('paid API access'), findsOneWidget);
      expect(find.text('Choose model'), findsNothing);
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(find.text('OpenAI API key'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Live settings'));
      await tester.pumpAndSettle();
      expect(find.text('Caption delay'), findsOneWidget);
      expect(find.text('CPU threads'), findsNothing);
      await tester.enterText(find.byType(TextFormField).first, 'en, fr');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final options = await LiveOptions.load('');
      expect(options.openAI, isTrue);
      expect(options.languageCodes, ['en', 'fr']);
      expect(starts, 0);
      await tester.tap(find.text('Start OpenAI Live'));
      await tester.pumpAndSettle();
      expect(starts, 1);
      expect(saved.single.onDevice, isFalse);
      expect(saved.single.host, 'api.openai.com');
      expect(saved.single.engine, 'gpt-live-transcribe');
      await tester.tap(find.text('On device'));
      await tester.pumpAndSettle();
      expect(find.text('Start OpenAI Live'), findsNothing);
      expect((await LiveOptions.load('')).openAI, isFalse);
    },
  );

  testWidgets('permission denial opens neither microphone nor decoder', (
    tester,
  ) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(LiveSession.channel, (call) async {
      calls.add(call.method);
      return null;
    });
    final session = LiveSession(
      save: (_) async => fail('No history expected'),
      permission: () async => false,
      decoder: () => fail('No decoder expected'),
    );
    addTearDown(session.dispose);
    await session.start(_installed, const LiveOptions());
    expect(session.error, contains('microphone access'));
    expect(session.active, isFalse);
    expect(calls, isNot(contains('start')));
  });

  testWidgets('Live settings show applicable options and persist beam width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const LiveSettingsPage(
                    initial: LiveOptions(modelId: LiveOptions.qwen),
                  ),
                ),
              ),
              child: const Text('Open'),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Maximum new tokens'), findsOneWidget);
    expect(find.text('Window length'), findsOneWidget);
    await tester.tap(find.text('Streaming'));
    await tester.pumpAndSettle();
    expect(find.text('Window length'), findsNothing);
    expect(find.text('Beam width'), findsNothing);
    await tester.tap(find.text('Beam'));
    await tester.pumpAndSettle();
    expect(find.text('Beam width'), findsOneWidget);
    await tester.tap(find.byType(Slider).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final options = await LiveOptions.load(LiveOptions.parakeet);
    expect(options.streaming && options.beam, isTrue);
    expect(options[LiveParam.paths], 5);
    expect(options.windowModel, LiveOptions.qwen);
  });

  testWidgets(
    'OpenAI key is masked, replaceable, removable and scoped to its server',
    (tester) async {
      const channel = MethodChannel('local_whisper/setup');
      final secrets = <String, String>{};
      final keys = RemoteKeyStore(NativeSetupService());
      final openAI = resolveEndpoint('https://api.openai.com/v1');
      messenger.setMockMethodCallHandler(channel, (call) async {
        final id = call.arguments['account'] as String;
        switch (call.method) {
          case 'secretGet':
            return secrets[id];
          case 'secretSet':
            secrets[id] = call.arguments['value'] as String;
            return null;
          case 'secretDelete':
            return secrets.remove(id) != null;
        }
        fail('Unexpected native call');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: OpenAIKeyDialog(keys: keys)),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).obscureText, isTrue);
      await tester.tap(find.text('Save key'));
      await tester.pumpAndSettle();
      expect(secrets, isEmpty);
      for (final label in ['Save key', 'Replace key']) {
        final value = 'test-value-${label.length}';
        await tester.enterText(field, value);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(field).controller!.text, isEmpty);
        expect(await keys.read(openAI), value);
        expect(
          await keys.read(resolveEndpoint('https://example.org/v1')),
          isNull,
        );
        expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      }
      await tester.tap(find.text('Remove key'));
      await tester.pumpAndSettle();
      expect(secrets, isEmpty);
      expect(find.text('Save key'), findsOneWidget);
    },
  );
}
