import 'package:flutter_test/flutter_test.dart';
import 'package:local_whisper_flutter/src/app.dart';
import 'package:local_whisper_flutter/src/audio_processing.dart';
import 'package:local_whisper_flutter/src/models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(SharedPreferences.resetStatic);

  test('presets persist and original bypasses the processor', () async {
    final profile = await AudioProcessing.load();
    expect(profile.preset, AudioPreset.balanced);
    expect(profile.suppression, 2);
    for (final preset in AudioPreset.values) {
      final selected = profile.select(preset);
      expect(await selected.save(), isTrue);
      final restored = await AudioProcessing.load();
      expect(restored.native(), selected.native());
      expect(restored.enabled, preset != AudioPreset.original);
    }
    expect(profile.select(AudioPreset.noisy).suppression, 3);
    expect(profile.select(AudioPreset.quiet).suppression, 1);
    expect(
      profile.select(AudioPreset.distant)[GainParam.maxGain],
      greaterThan(24),
    );
  });

  test(
    'clamps custom inputs and only requests original audio for WAV export',
    () async {
      final profile = const AudioProcessing()
          .customize(
            suppression: 9,
            highPass: false,
            vad: false,
            automatic: false,
          )
          .customize(parameter: GainParam.maxGain, value: 2)
          .customize(parameter: GainParam.manualGain, value: -99)
          .customize(originalWav: true);
      await profile.save();
      final restored = await AudioProcessing.load();
      expect(restored.preset, AudioPreset.custom);
      expect(restored.native(), containsPair('initialGain', 2));
      expect(restored.native(), containsPair('manualGain', -12));
      expect(restored.suppression, 4);
      expect(restored.highPass || restored.automatic || restored.vad, isFalse);
      expect(restored.native()['originalWav'], isFalse);
      expect(restored.native(retainAudio: true)['originalWav'], isTrue);
      await (await SharedPreferences.getInstance()).setString(
        AudioProcessing.key,
        '{',
      );
      expect((await AudioProcessing.load()).preset, AudioPreset.balanced);
    },
  );

  test('recording distinguishes bypass from a negative speech result', () {
    for (final speech in [null, false, true]) {
      final audio = RecordedAudio.fromJson({
        'audioPath': '/sample.wav',
        'heardSpeech': ?speech,
      }, fallbackLocale: 'en');
      expect(audio.heardSpeech, speech);
    }
  });

  testWidgets(
    'compact settings switch to manual gain and save a custom preset',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      const AudioSettingsPage(initial: AudioProcessing()),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('Balanced'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Automatic gain'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Automatic gain'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Manual gain'));
      expect(find.text('Manual gain'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final saved = await AudioProcessing.load();
      expect(saved.preset, AudioPreset.custom);
      expect(saved.automatic, isFalse);
    },
  );
}
