import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_online_audio.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final secrets = <String, String>{};
  setUp(() async {
    secrets.clear();
    HaleyHeadlessTurn.cardUnlocked = true;
    HaleyQuestions.instance.clear();
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'ai_provider': 'gemini',
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('haley/models'),
      (call) async => switch (call.method) {
        'first' when call.arguments == 'song' => 'online',
        'picks' => {'song.primary': 'online'},
        _ => null,
      },
    );
    messenger.setMockMethodCallHandler(const MethodChannel('haley/secrets'), (call) async {
      final args = (call.arguments as Map).cast<String, String>();
      if (call.method == 'get') return secrets[args['name']];
      secrets[args['name']!] = args['value']!;
      return true;
    });
    await SettingsService.instance.init();
    await SettingsService.instance.setProviderKey('gemini', 'synthetic');
  });

  for (final (surface, isPair) in [(AskSurface.screen, false), (AskSurface.card, false), (AskSurface.card, true)]) {
    test(
      '${surface.name}: selected song model returns its card (two steps: $isPair)',
      () async {
        final dir = Directory.systemTemp.createTempSync('haley-song-test-');
        addTearDown(() async {
          // The compound run flushes history after announcing the saved item.
          // Windows can still have the disposable fixture's log open briefly.
          for (var retry = 0; retry < 10; retry++) {
            try {
              if (await dir.exists()) await dir.delete(recursive: true);
              return;
            } on FileSystemException catch (e) {
              if (e.osError?.errorCode != 32 || retry == 9) rethrow;
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          }
        });
        final queue = HaleyJobQueue(dir, owner: surface.name);
        var requests = 0;
        final news = <Map<String, Object?>>[];
        final mockedWav = List<int>.filled(48, 0)
          ..setAll(0, ascii.encode('RIFF'))
          ..setAll(8, ascii.encode('WAVE'));
        final turn = HaleyHeadlessTurn(
          jobs: () async => queue,
          now: () => '9:00 AM',
          announce: news.add,
          quick: const [],
          onlineAudioForTest: () => HaleyOnlineAudio(
            client: () => MockClient((req) async {
              requests++;
              expect(req.headers['x-goog-api-key'], 'synthetic');
              return http.Response(
                jsonEncode({
                  'status': 'completed',
                  'steps': [
                    {
                      'type': 'model_output',
                      'content': [
                        {
                          'type': 'audio',
                          'mime_type': 'audio/wav',
                          'data': base64Encode(mockedWav),
                        },
                      ],
                    },
                  ],
                }),
                200,
              );
            }),
          ),
          audio: (method, [args]) async {
            if (method == 'canKeepMade') return true;
            expect(method, 'keepMade');
            return {'id': 'fixture', 'version': 'sample-version'};
          },
        );
        HaleyRuns.jobs = () async => queue;
        HaleyRuns.instance.resetForTest();
        addTearDown(() {
          HaleyRuns.jobs = HaleyJobQueue.shared;
          HaleyRuns.instance.resetForTest();
        });
        const single = 'make a song about my cat';
        final request = isPair ? '$single; what time is it' : single;
        const by = AskSource.ownerVoice;
        final started = await HaleyAsk(
          request,
          surface: surface,
          source: by,
        ).take(() => isPair ? turn.dispatchFromHome(request) : turn.startLongJob(request));
        if (isPair) {
          expect(started?['handled'], isTrue);
        } else {
          expect(started?['working'], true);
        }
        expect(HaleyQuestions.instance.buttons, isEmpty);
        await turn.job;
        if (isPair) {
          final limit = DateTime.now().add(const Duration(seconds: 3));
          while (!news.any((n) => n['id'] == 'fixture') && DateTime.now().isBefore(limit)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
        expect(requests, 1, reason: news.toString());
        expect(
          news.any((e) => e['kind'] == 'audio' && e['id'] == 'fixture'),
          isTrue,
        );
        expect(news.any((e) => '${e['spoken']}'.contains('Google Lyria')), isTrue);
      },
    );
  }
}
