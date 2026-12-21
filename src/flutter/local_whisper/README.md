# Local Whisper

This Flutter app is Local Whisper's mobile speech-to-text implementation for iOS and Android.

Mobile is both the recorder app and the keyboard. Record in the app, keep model packs and history on the device, and use modes to shape the finished text. The iOS keyboard extension and Android input method bring Local Whisper actions into other apps.

iOS records with `AVAudioEngine` and transcribes locally with WhisperKit/Core ML or Apple SpeechTranscriber on supported iOS 26 hardware. Android records 16 kHz mono WAV audio, transcribes on-device with `sherpa_onnx`, and owns the native input method and setup path. There is no cloud speech fallback.

## Microphone processing on Android

Open **Settings → Audio processing** or **Live settings → Audio processing**. Tap **Save** to apply the settings to the next Record or Live session. Resuming a paused session keeps its original settings. The phone processes the microphone signal before local recognition or upload to the server you selected. The filters work offline.

Start with **Balanced** for a steady fan or air conditioner. Try **Noisy room** if fan noise still triggers captions. If soft words disappear, try **Quiet room** or reduce suppression. **Distant speaker** allows more gain, which can also raise room noise. **Original** bypasses the app’s filters, gain, limiter and speech detector. The phone can still apply its own microphone processing.

Changing a filter or gain control selects **Custom**. The 80 Hz high-pass filter reduces rumble. Noise suppression ranges from Off to Very high. Expand **Gain limits and speed** to adjust the maximum and initial boost, adjustment rate, headroom and background noise target. More headroom leaves more room for peaks. A lower noise target limits how much background noise automatic gain can raise. Turn off **Automatic gain** to use a fixed level. Both gain modes include a peak limiter. A limiter cannot restore audio already distorted at the microphone.

Tap **Audio levels** while recording to compare the microphone input and processed output in dBFS. The display shows the gain applied after filtering and, with speech detection on, a speech indicator and an estimate of the output noise during pauses.

With **Speech detection** on, Record holds a clip with no detected speech before transcription or upload. Tap **Try again** to transcribe it anyway or **Delete recording** to discard it. Live uses speech detection together with its volume threshold. OpenAI Live keeps a short lead-in and sends some surrounding sound with speech. These controls do not remove every background sound or other speakers.

**Keep audio for WAV export** in Live settings saves the processed signal by default. Switch on **Export original Live audio** under Audio processing to save the microphone signal before filtering while still transcribing the processed signal. This setting alone does not enable audio retention.

## Live transcription on Android

Open **Live** (the waveform beside Record) and choose **On device** or **OpenAI**. The choice is separate from Record. Selecting a provider does not start the microphone.

### On device

Under **Live settings**, choose a local mode, tap **Save** and download the selected model if needed. Tap **Start listening** with the app open. Both local modes work offline once the files are installed. Neither mode sends audio to OpenAI or falls back to a server.

- **Windowed** uses the existing Parakeet-TDT or Qwen3-ASR pack. Adjust window length, overlap, preview interval and the pause that finishes a phrase. Qwen also offers language selection and a limit on new tokens per window. A longer preview interval reduces repeated work on slower phones.
- **Streaming** uses a separate English Zipformer download (about 73 MB). Choose greedy search for speed or beam search with an adjustable beam width. Set trailing silence after speech, the idle reset interval and maximum phrase length.

Both modes let you set CPU threads, speech threshold, caption size and automatic scrolling. Change recognition settings between sessions. If quiet voices are missed, lower the threshold. If the phone falls behind, Live skips interim previews and shows the delay. A full minute of queued audio stops capture with a warning.

### OpenAI Live Transcribe

Select **Live → OpenAI → API key** to enter your own key. **Start OpenAI Live** streams microphone audio to `api.openai.com` using [gpt-live-transcribe](https://developers.openai.com/api/docs/guides/realtime-transcription). This option needs internet access and incurs API charges. No local model download is needed. The app uses the OpenAI endpoint even when Record uses another server. A lost connection stops the session. Completed phrases remain in History.

Use **Live settings** to change caption delay, add expected language codes such as `en, fr`, list keywords and describe the recording. Hints are saved in the app's settings and sent to OpenAI for this mode. Leave them empty for automatic recognition. The phone detects pauses and controls phrase length and speech threshold. Subtitle times are based on captured audio.

### Recording and export

Highlighted text can change. Final phrases are saved to a single History entry as you speak. **Pause** finishes the current phrase and releases the microphone and any OpenAI connection. **Resume** continues the same timeline, excluding the pause. **Stop** processes remaining audio. While listening, a microphone foreground service supports screen lock. Allow notifications to see the Stop action. Keep the app in recent tasks until the session finishes.

Copy the result or export plain text, Markdown or SRT subtitles from Live or History. Times mark phrase boundaries. To save audio, enable **Keep audio for WAV export** before recording, then export the temporary WAV after Stop. The WAV uses about 115 MB per hour, is separate from History, and can be cleared by the system, starting another session, deleting the transcript or closing the app.

## Optional OpenAI API key

In **Settings → Remote server → OpenAI API key**, save, replace or remove the same key used by OpenAI Live. The app uses per-server storage backed by Android Keystore or iOS Keychain. Saving a key keeps your current model and server selection. To use the key for Record, explicitly configure OpenAI in **Remote server settings** and select the remote model.

## Building Android audio processing

Install Android SDK CMake 3.22.1 and the Flutter SDK’s NDK version. The first native build fetches two SHA-256-pinned WebRTC source archives for [gain control and speech detection](https://github.com/Enaium/webrtc-agc2) and [noise suppression](https://github.com/cpuimage/WebRTC_NS_CPP). The APK includes the third-party notices in `assets/audio-licenses.txt`. Processing runs on 10 ms frames of 16 kHz mono audio. It needs no runtime download.

To test the same processor on a development machine with CMake and a C++20 compiler, run the following from this directory.

```bash
cmake -S android/app/src/main/cpp -B build/audio -DCMAKE_BUILD_TYPE=Release
cmake --build build/audio --config Release
ctest --test-dir build/audio -C Release --output-on-failure
```

Set `LOCAL_WHISPER_AUDIO_TEST` to the absolute path of the resulting `audio_test` executable alongside the real-model fixture settings below. The inference tests then process fan noise, recorded speech and their mixture before recognition.

## Checks

```bash
flutter pub get
flutter analyze
flutter test
flutter build ios --simulator --debug
flutter build apk --debug
# after WhisperKit is installed on a simulator:
flutter test integration_test/native_transcription_test.dart -d <simulator-id> --dart-define=LOCAL_WHISPER_MODEL_PATH=<installed-model-folder>
# on supported physical iOS 26 hardware:
flutter test integration_test/native_transcription_test.dart -d <device-id> --dart-define=LOCAL_WHISPER_E2E_MODEL=apple_speech
# Android emulator QA seed:
flutter build apk --debug --dart-define=LOCAL_WHISPER_QA_SEED=true
```

For the optional real-model tests, set `LOCAL_WHISPER_LIVE_FIXTURES` to a directory containing the unpacked catalog packs in `parakeet/`, `qwen/` and `zip/`. Copy the [Zipformer sample](https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-2023-06-26/tree/672fbf1b30579d6585301139bb363f42a0ad4a24/test_wavs) `0.wav` into `zip/`. Set `LOCAL_WHISPER_SHERPA_LIB` to the native sherpa-onnx library directory for your host if needed. Run `flutter test test/live_inference_test.dart`. Keep model files outside the checkout.

## Structure

- `lib/src/app.dart`: app shell, tabs, recording flow, error handling, history, modes, settings.
- `lib/src/native_speech_service.dart`: Flutter method/event channel client.
- `lib/src/text_polisher.dart`: local grammar cleanup, spoken punctuation, filler removal, built-in modes.
- `lib/src/history_store.dart`: on-device settings/history/mode persistence.
- `lib/src/model_store.dart`: Local Whisper model catalog, cancelable Hugging Face snapshot installer, manifest verification, and install/remove state.
- `ios/Runner/LocalSpeechBridge.swift`: native iOS recording plus WhisperKit and Apple SpeechTranscriber bridges.
- `../../../LocalWhisperUI/Sources/AppleSpeechCore/AppleSpeechCore.swift`: shared SpeechAnalyzer implementation.
- `ios/LocalWhisperKeyboard/`: native Local Whisper keyboard extension.
- `android/app/src/main/kotlin/info/gabrimatic/localwhisper/MainActivity.kt`: native Android method/event channel bridge.
- `android/app/src/main/kotlin/info/gabrimatic/localwhisper/LocalWhisperInputMethodService.kt`: native Android Local Whisper input method.
- `lib/src/sherpa_speech_service.dart`: Flutter-side Android sherpa-onnx transcription runtime.
- `lib/src/app_live*.dart`, `live_session.dart`, `live_options.dart` and `live_decoder.dart` implement the Live controls, session, settings, export and on-device speech worker.
- `android/app/src/main/kotlin/info/gabrimatic/localwhisper/LiveMicrophoneService.kt` captures microphone frames and handles notification Stop.
- `assets/app_icon/app_icon_1024.png`: shared source icon used for Flutter iOS, Android launcher icons, and mirrored macOS app assets.

## Current Flow

1. On first launch, hold the shell behind the loading state until stored setup state is known.
2. Run the full-screen setup flow: welcome, inline model-pack install, microphone permission, keyboard/input-method handoff, and practice.
3. Open the platform settings page for keyboard setup and app permissions on request, then verify the keyboard by switching to Local Whisper Keyboard in the practice field and tapping Verify on the keyboard/input method.
4. Check the selected local model state before requesting microphone permission.
5. Start native recording through the platform bridge.
6. Stop recording and transcribe the file with the selected local engine.
7. Return the raw transcript to Flutter.
8. Apply local cleanup and the selected dictation mode.
9. Copy the result, show it in the app, and save searchable local history.

## Model Packs

- Parakeet-TDT 0.6B Android: `csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-ultra-int8` (~671 MB ONNX snapshot).
- Qwen3-ASR 0.6B Android: `csukuangfj2/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25` (~987 MB ONNX snapshot).
- Qwen3-ASR MLX: `mlx-community/Qwen3-ASR-1.7B-bf16` (~3.8 GB snapshot).
- Parakeet-TDT v3 MLX: `mlx-community/parakeet-tdt-0.6b-v3` (~2.3 GB snapshot).
- Kokoro-82M TTS: `mlx-community/Kokoro-82M-bf16` (~371 MB snapshot).
- WhisperKit Large v3: `argmaxinc/whisperkit-coreml`, wired to `openai_whisper-large-v3-v20240930_626MB`.
- Apple SpeechTranscriber: iOS 26 language asset managed by `AssetInventory`; support is checked for the current device and locale.
- Bundled deterministic cleanup engine.

The setup model step shows the recommended pack inline with install progress: WhisperKit on iOS and Parakeet-TDT v3 INT8 ONNX on Android. The optional model list opens as an in-place sheet, so first-run setup does not detour to the Models tab.

WhisperKit Large v3 and Apple SpeechTranscriber are wired for iOS transcription. Parakeet-TDT v3 INT8 ONNX and Qwen3-ASR 0.6B INT8 ONNX are wired for Android through sherpa-onnx. These are local packs, not hosted APIs.

## Brand System

- Graphite background: `#091013`.
- Panel color: `#121821`.
- Mint accent: `#75E3BE`.
- Violet accent: `#AFA2FF`.
- Flutter iOS, Android, keyboard surfaces, and the macOS Swift UI use the same accent palette and app-icon source.

## Setup and Settings

- First-run setup is linear and repeatable from Settings.
- Setup does not allow step jumping from the progress indicator.
- The keyboard step opens platform settings, explains the keyboard path, verifies through a real token inserted by the keyboard/input method, and lets you finish without the keyboard when you choose that path.
- Record keeps the primary action obvious: `Start talking` begins recording when the selected platform model is installed; `Install model` opens Models when it is not. Recording shows elapsed time, a stop button, and the level meter.
- Settings groups advanced controls into focused sections for status, recording, cleanup, keyboard behavior, privacy, and onboarding replay.

## Android Notes

- If every model download fails in an older release APK, update the APK: older builds omitted `android.permission.INTERNET`. The permission now lives in the main manifest so release builds can download packs. Install the update over the existing app to retain its data; it must use the same signing certificate.

- Android uses `local_whisper/speech`, `local_whisper/levels`, and `local_whisper/setup` channels behind the same Dart APIs as iOS.
- Android uses the stable application ID `info.gabrimatic.localwhisper` and the same Local Whisper launcher mark as iOS/macOS.
- The Android input method exposes Insert latest transcript, Verify, punctuation, space, new-line, delete, settings, and haptics. Add `android.permission.VIBRATE` with the input method so haptics never crash the app.
- Android debug QA can seed the recommended pack and interaction data with `--dart-define=LOCAL_WHISPER_QA_SEED=true`.
- Android records WAV audio through `AudioRecord`, hands the path to Flutter, and transcribes in a background isolate with sherpa-onnx. Do not add Android cloud speech fallback.
- While a stopped recording is transcribed, `TranscriptionService` runs as a foreground service (media processing on Android 15+, data sync on Android 10 to 14) with an ongoing notification, so Android does not kill the work when the app goes to the background. The notification permission is asked together with the microphone on Android 13+; without it the notification is hidden and the work is still protected. If Android refuses to start the service, the transcription runs as before.

## Supported Edge Cases

- Permission denied or not yet granted.
- First-run bootstrap before stored setup state loads.
- Selected model not installed.
- Model choices shown during setup without leaving setup.
- Keyboard extension not enabled, not opened yet, or blocked in secure text fields.
- Duplicate start/stop taps.
- App backgrounding during recording.
- Short recordings.
- Empty transcript or no detected speech.
- Max-duration auto-stop.
- Local persistence decode failures.
- Missing installed model files.
- Corrupt or incomplete installed model files.
- Partial model download cleanup.
- Canceled model downloads.
- Copy/retry from history.
