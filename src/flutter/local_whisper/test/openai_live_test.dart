import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_whisper_flutter/src/live_options.dart';
import 'package:local_whisper_flutter/src/models.dart';
import 'package:local_whisper_flutter/src/openai_live_decoder.dart';
import 'package:local_whisper_flutter/src/remote_engine.dart';
import 'package:local_whisper_flutter/src/setup_service.dart';

class _Keys extends RemoteKeyStore {
  _Keys() : super(NativeSetupService());
  int reads = 0;
  String? value = 'dummy-local-test';
  @override
  Future<String?> read(RemoteEndpoint endpoint) async {
    expect(endpoint.account, 'api.openai.com');
    reads++;
    return value;
  }
}

const _cloud = LiveOptions(
  openAI: true,
  delay: 'high',
  languages: 'EN, fr, en',
  keywords: 'Whisper, test phrase',
  prompt: 'Local test',
  values: {LiveParam.cloudQuiet: 300},
);

Uint8List _speech() {
  final samples = Int16List(1600)..fillRange(0, 1600, 2400);
  return Uint8List.view(samples.buffer);
}

Future<OpenAILiveDecoder> _server(
  _Keys keys,
  void Function(WebSocket socket, Map<String, dynamic> msg) onMessage,
) async {
  final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final sockets = <WebSocket>[];
  http.listen((request) async {
    final ws = await WebSocketTransformer.upgrade(request);
    sockets.add(ws);
    ws.listen(
      (raw) => onMessage(ws, jsonDecode(raw as String) as Map<String, dynamic>),
    );
  });
  addTearDown(() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await http.close(force: true);
  });
  final decoder = OpenAILiveDecoder(
    keys,
    connect: (url, headers) async {
      expect(url, 'wss://api.openai.com/v1/realtime?intent=transcription');
      expect(
        headers[HttpHeaders.authorizationHeader],
        'Bearer dummy-local-test',
      );
      return WebSocket.connect('ws://127.0.0.1:${http.port}/');
    },
  );
  addTearDown(decoder.close);
  return decoder;
}

void main() {
  test(
    'local mode, malformed hints and missing keys never open a socket',
    () async {
      final keys = _Keys();
      var connections = 0;
      final decoder = OpenAILiveDecoder(
        keys,
        connect: (_, _) async {
          connections++;
          fail('Unexpected connection');
        },
      );
      addTearDown(decoder.close);
      for (final options in [
        const LiveOptions(),
        _cloud.copyWith(languages: 'not-a-code'),
        _cloud.copyWith(keywords: 'invalid<keyword>'),
      ]) {
        await expectLater(
          decoder.open(options, ''),
          throwsA(isA<LocalWhisperException>()),
        );
      }
      expect(keys.reads, 0);
      keys.value = null;
      await expectLater(
        decoder.open(_cloud, ''),
        throwsA(
          isA<LocalWhisperException>().having(
            (e) => e.message,
            'message',
            contains('API key'),
          ),
        ),
      );
      expect(connections, 0);
    },
  );

  test(
    'WebSocket streams PCM, matches early deltas and reorders final captions',
    () async {
      final keys = _Keys();
      final packets = <Uint8List>[];
      var commits = 0;
      final decoder = await _server(keys, (socket, msg) {
        void send(Map<String, Object?> event) => socket.add(jsonEncode(event));
        switch (msg['type']) {
          case 'session.update':
            expect(msg['session']['type'], 'transcription');
            final input = msg['session']['audio']['input'];
            expect(input['turn_detection'], isNull);
            expect(input['format'], {'type': 'audio/pcm', 'rate': 24000});
            expect(input['transcription'], {
              'model': 'gpt-live-transcribe',
              'delay': 'high',
              'languages': ['en', 'fr'],
              'prompt': 'Local test',
              'keywords': ['Whisper', 'test phrase'],
            });
            send({'type': 'session.updated'});
          case 'input_audio_buffer.append':
            packets.add(base64Decode(msg['audio'] as String));
            if (packets.length == 1) {
              for (final delta in ['First', ' words']) {
                send({
                  'type': 'conversation.item.input_audio_transcription.delta',
                  'item_id': 'i1',
                  'delta': delta,
                });
              }
            }
          case 'input_audio_buffer.commit':
            commits++;
            send({
              'type': 'input_audio_buffer.committed',
              'item_id': 'i$commits',
            });
            if (commits == 2) {
              for (final i in [2, 1]) {
                send({
                  'type':
                      'conversation.item.input_audio_transcription.completed',
                  'item_id': 'i$i',
                  'transcript': 'final $i',
                });
              }
            }
          default:
            fail('Unexpected event');
        }
      });
      await decoder.open(_cloud, '');
      await decoder.accept(_speech());
      var partial = '';
      for (var i = 0; i < 100 && partial != 'First words'; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        partial = (await decoder.accept(Uint8List(0))).partial;
      }
      expect(partial, 'First words');
      expect(commits, 0);
      expect(packets.single, hasLength(4800));
      expect(
        ByteData.sublistView(packets.single).getInt16(4798, Endian.little),
        2400,
      );
      await decoder.accept(Uint8List(9600));
      final result = await decoder.accept(_speech(), flush: true);
      expect(commits, 2);
      expect(result.error, isNull);
      expect(result.partial, isEmpty);
      expect(result.cues.map((c) => c.text), ['final 1', 'final 2']);
      expect(result.cues.map((c) => c.startMs), [0, 400]);
      expect(result.cues.map((c) => c.endMs), [400, 500]);
      await decoder.open(_cloud, '');
      final silence = await decoder.accept(Uint8List(16000), flush: true);
      expect(silence.cues, isEmpty);
      expect(silence.elapsedMs, 1000);
      expect(commits, 2);
      expect(packets, hasLength(5));
      expect(keys.reads, 2);
    },
  );

  test(
    'an API error ends a pending commit without echoing sensitive fields',
    () async {
      final decoder = await _server(_Keys(), (socket, msg) {
        if (msg['type'] == 'session.update') {
          socket.add(jsonEncode({'type': 'session.updated'}));
        } else if (msg['type'] == 'input_audio_buffer.commit') {
          socket.add(
            jsonEncode({
              'type': 'error',
              'error': {
                'code': 'insufficient_quota',
                'message': 'dummy-local-test',
              },
            }),
          );
        }
      });
      await decoder.open(_cloud, '');
      final result = await decoder.accept(_speech(), flush: true);
      expect(result.error, contains('billing'));
      expect(result.error, isNot(contains('dummy-local-test')));
      expect(result.cues, isEmpty);
    },
  );

  test(
    'disconnect releases a waiting final caption and reports the interruption',
    () async {
      final decoder = await _server(_Keys(), (socket, msg) {
        if (msg['type'] == 'session.update') {
          socket.add(jsonEncode({'type': 'session.updated'}));
        } else if (msg['type'] == 'input_audio_buffer.commit') {
          socket.close();
        }
      });
      await decoder.open(_cloud, '');
      final result = await decoder
          .accept(_speech(), flush: true)
          .timeout(const Duration(seconds: 3));
      expect(result.error, contains('disconnected'));
      expect(result.cues, isEmpty);
    },
  );

  test('loud non-speech sends no audio to OpenAI', () async {
    final messages = <String>[];
    final decoder = await _server(_Keys(), (socket, msg) {
      messages.add(msg['type'] as String);
      if (msg['type'] == 'session.update') {
        socket.add(jsonEncode({'type': 'session.updated'}));
      }
    });
    await decoder.open(_cloud, '');
    for (var i = 0; i < 20; i++) {
      await decoder.accept(_speech(), speech: false);
    }
    final result = await decoder.accept(Uint8List(0), flush: true);
    expect(result.elapsedMs, 2000);
    expect(result.cues, isEmpty);
    expect(messages, ['session.update']);
  });

  test('rejected session fails before microphone capture', () async {
    final decoder = await _server(_Keys(), (socket, msg) {
      socket.add(
        jsonEncode({
          'type': 'error',
          'error': {'code': 'invalid_api_key', 'message': 'dummy-local-test'},
        }),
      );
    });
    await expectLater(
      decoder.open(_cloud, ''),
      throwsA(
        isA<LocalWhisperException>().having(
          (e) => e.message,
          'message',
          allOf(contains('rejected'), isNot(contains('dummy-local-test'))),
        ),
      ),
    );
  });
}
