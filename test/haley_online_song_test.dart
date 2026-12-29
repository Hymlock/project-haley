import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';
import 'package:private_agent/services/haley_online_audio.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final settings = SettingsService.instance;
  var pick = 'online';
  var explicit = true;
  setUp(() async {
    pick = 'online';
    explicit = true;
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'ai_provider': 'gemini',
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('haley/models'),
      (call) async => switch (call.method) {
        'first' when call.arguments == 'song' => pick,
        'picks' => explicit ? {'song.primary': pick} : <String, String>{},
        _ => null,
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.local.haley/secrets'),
      (call) async => true,
    );
    await settings.init();
    await settings.setProviderKey('gemini', 'synthetic');
  });

  test('automatic online rank is not an explicit paid choice', () async {
    explicit = false;
    expect(await HaleyOnlineAudio.prepare(), isNull);
  });

  http.Response made() {
    final bytes = List<int>.filled(46, 0)
      ..setAll(0, ascii.encode('RIFF'))
      ..setAll(8, ascii.encode('WAVE'));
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
                'data': base64Encode(bytes),
              },
            ],
          },
        ],
      }),
      200,
    );
  }

  test(
    'an approved spoken song enters the existing keepMade catalog method once',
    () async {
      final pin = (await HaleyOnlineAudio.prepare())!;
      final route = HaleyOnlineAudio(
        client: () => MockClient((_) async => made()),
      );
      final song = parseSong('make a song about my cat')!;
      final result = await route.run(
        song,
        (method, [args]) async {
          if (method == 'canKeepMade') return true;
          expect(method, 'keepMade');
          expect((args as Map)['label'], song.caption);
          return {'id': 'sample', 'version': 'v'};
        },
        approved: pin,
        externallyStopped: () => false,
      );
      expect(result.state, OnlineAudioState.kept);
      expect(result.item?['id'], 'sample');
    },
  );

  test(
    'a pinned local model or changed key does not start a network job',
    () async {
      final pin = (await HaleyOnlineAudio.prepare())!;
      final route = HaleyOnlineAudio(
        client: () => throw StateError('unexpected HTTP'),
      );
      Future<Object?> noKeep(String method, [Object? args]) async =>
          throw StateError('unexpected keep');
      final song = parseSong('make a song about my cat')!;
      pick = 'ace-step';
      expect(await HaleyOnlineAudio.prepare(), isNull);
      expect(
        (await route.run(
          song,
          noKeep,
          approved: pin,
          externallyStopped: () => false,
        )).state,
        OnlineAudioState.usePhone,
      );
      pick = 'online';
      await settings.setProviderKey('gemini', 'replacement');
      expect(
        (await route.run(
          song,
          noKeep,
          approved: pin,
          externallyStopped: () => false,
        )).state,
        OnlineAudioState.usePhone,
      );
    },
  );

  test(
    'provider refusal invites local fallback, but an unfiled success does not',
    () async {
      final song = parseSong('make a song about my cat')!;
      final pin = (await HaleyOnlineAudio.prepare())!;
      final refused = HaleyOnlineAudio(
        client: () => MockClient((_) async => http.Response('', 403)),
      );
      final got = await refused.run(
        song,
        (method, [args]) async => method == 'canKeepMade'
            ? true
            : throw StateError('unexpected keep'),
        approved: pin,
        externallyStopped: () => false,
      );
      expect(got.state, OnlineAudioState.usePhone);
      final route = HaleyOnlineAudio(
        client: () => MockClient((_) async => made()),
      );
      final notKept = await route.run(
        song,
        (method, [args]) async => method == 'canKeepMade' ? true : null,
        approved: pin,
        externallyStopped: () => false,
      );
      expect(notKept.state, OnlineAudioState.notKept);
    },
  );

  test('going offline while the result is in flight never files it', () async {
    final pin = (await HaleyOnlineAudio.prepare())!;
    final song = parseSong('make a song about my cat')!;
    final route = HaleyOnlineAudio(
      client: () => MockClient((_) async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('haley_online_allowed', false);
        return made();
      }),
    );
    final got = await route.run(
      song,
      (method, [args]) async =>
          method == 'canKeepMade' ? true : throw StateError('unexpected keep'),
      approved: pin,
      externallyStopped: () => false,
    );
    expect(got.state, OnlineAudioState.usePhone);
  });
}
