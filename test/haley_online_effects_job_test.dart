import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_online_audio.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_seed_effects.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    HaleyQuestions.instance.clear();
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'ai_provider': 'openrouter',
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('haley/models'),
      (call) async => switch (call.method) {
        'first' when call.arguments == 'sound' => 'online',
        'picks' => {'sound.primary': 'online'},
        _ => null,
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.local.haley/secrets'),
      (_) async => true,
    );
    await SettingsService.instance.init();
    await SettingsService.instance.setProviderKey('openrouter', 'synthetic');
  });

  for (final code in [200, 503]) {
    test(
      'spoken sound effect $code uses approved shared queue and one maker',
      () async {
        final dir = Directory.systemTemp.createTempSync('haley-sound-test-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final queue = HaleyJobQueue(dir, owner: 'sound-host');
        var sent = 0, converted = 0;
        http.Request? captured;
        final calls = <String>[];
        final news = <Map<String, Object?>>[];
        final wav = Uint8List(46)
          ..setAll(0, ascii.encode('RIFF'))
          ..setAll(8, ascii.encode('WAVE'));
        final turn = HaleyHeadlessTurn(
          jobs: () async => queue,
          announce: news.add,
          quick: const [],
          onlineAudioForTest: () => HaleyOnlineAudio(
            toWave: (bytes, seconds) async {
              converted++;
              expect(bytes, [1, 2, 3]);
              return wav;
            },
            client: () => MockClient((request) async {
              sent++;
              captured = request;
              return http.Response.bytes(
                [1, 2, 3],
                code,
                headers: {'content-type': 'audio/mpeg'},
              );
            }),
          ),
          audio: (method, [args]) async {
            if (method == 'canKeepMade') return true;
            calls.add(method);
            if (method == 'available') return true;
            if (method == 'keepMade') expect((args as Map)['bytes'], wav);
            return {'id': 'fixture', 'version': 'sample-version'};
          },
        );
        const request = 'make the sound of rain on glass';
        const by = AskSource.ownerVoice, surface = AskSurface.card;
        final started = await HaleyAsk(
          request,
          surface: surface,
          source: by,
        ).take(() => turn.startLongJob(request));
        expect(started?['working'], true);
        await turn.job;
        expect(sent, 1);
        expect(captured!.url, HaleySeedEffects.endpoint);
        expect(captured!.followRedirects, isFalse);
        expect(captured!.headers['authorization'], 'Bearer synthetic');
        final body = jsonDecode(captured!.body) as Map;
        expect(body, {
          'model': HaleySeedEffects.model,
          'input':
              'Sound effect only, no speech, singing or music. 0-4 seconds: rain on glass',
          'response_format': 'mp3',
          'provider': {
            'only': ['seed'],
            'allow_fallbacks': false,
          },
        });

        expect(converted, code == 200 ? 1 : 0);
        expect(calls, code == 200 ? ['keepMade'] : ['available', 'generate']);
        expect(
          news.any((e) => e['kind'] == 'audio' && e['id'] == 'fixture'),
          isTrue,
        );
      },
    );
  }
}
