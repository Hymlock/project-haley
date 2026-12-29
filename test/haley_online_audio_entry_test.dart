import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/pipeline_studio/studio_services.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/screens/settings/haley_generated_audio_screen.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_media_tools.dart';
import 'package:private_agent/services/haley_online_audio.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const modelChannel = MethodChannel('haley/models');
  const secretChannel = MethodChannel('haley/secrets');
  const audioChannel = MethodChannel('com.local.haley/generated_audio');
  final saved = <Map<String, Object?>>[];
  final requests = <String>[];
  final wav = Uint8List(48)
    ..setAll(0, ascii.encode('RIFF'))
    ..setAll(8, ascii.encode('WAVE'));

  HaleyOnlineAudio fakeOnline() => HaleyOnlineAudio(
    client: () => MockClient((req) async {
      requests.add(req.url.host);
      if (req.url.host == 'openrouter.ai') {
        return http.Response.bytes([1, 2, 3], 200,
            headers: {'content-type': 'audio/mpeg'});
      }
      return http.Response(jsonEncode({
        'status': 'completed',
        'steps': [{
          'type': 'model_output',
          'content': [{
            'type': 'audio', 'mime_type': 'audio/wav', 'data': base64Encode(wav),
          }],
        }],
      }), 200);
    }),
    toWave: (_, _) async => wav,
  );

  Future<Object?> audio(String method, [Object? args]) async {
    switch (method) {
      case 'available':
        return false; // Online choice works without installed sound models.
      case 'list':
        return saved;
      case 'canKeepMade':
        return true;
      case 'keepMade':
        expect((args as Map)['bytes'], wav);
        final item = {
          'id': 'safe-item-${saved.length + 1}', 'version': 'v1',
          'label': args['label'] as String, 'audioKind': args['audioKind'] as String,
        };
        saved.add(item);
        return item;
      default:
        throw StateError('Unexpected audio call: $method');
    }
  }

  final secrets = <String, String>{};
  setUp(() async {
    secrets.clear();
    requests.clear();
    saved.clear();
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true});
    messenger.setMockMethodCallHandler(modelChannel, (call) async =>
        switch (call.method) {
          'picks' => {'song.primary': 'online', 'sound.primary': 'online'},
          'first' => 'online',
          _ => null,
        });
    messenger.setMockMethodCallHandler(secretChannel, (call) async {
      final args = (call.arguments as Map).cast<String, String>();
      if (call.method == 'get') return secrets[args['name']];
      secrets[args['name']!] = args['value']!;
      return true;
    });
    messenger.setMockMethodCallHandler(audioChannel,
        (call) => audio(call.method, call.arguments));
    await SettingsService.instance.init();
    await SettingsService.instance.setProviderKey('gemini', 'synthetic');
    await SettingsService.instance.setProviderKey('openrouter', 'synthetic');
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(modelChannel, null);
    messenger.setMockMethodCallHandler(secretChannel, null);
    messenger.setMockMethodCallHandler(audioChannel, null);
  });

  testWidgets('Generated Audio button keeps and selects the exact online result',
      (t) async {
    await t.pumpWidget(MaterialApp(home: HaleyGeneratedAudioScreen(
      onlineAudio: () => HaleyOnlineAudio(
        client: () => MockClient((_) async => throw StateError('transport fixture')),
        fetchEffects: (_, {required key, required prompt, required seconds, required stillAllowed}) async {
          expect(key, 'synthetic');
          expect(prompt, 'glass wind chime');
          expect(seconds, 4);
          expect(await stillAllowed(), isTrue);
          requests.add('openrouter.ai');
          return Uint8List.fromList([1, 2, 3]);
        },
        toWave: (_, _) async => wav,
      ),
      maker: (_, work, {cancelled, stop}) => work(),
    )));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'glass wind chime');
    await t.tap(find.text('Generate audio'));
    await t.pumpAndSettle();
    expect(requests, ['openrouter.ai']);
    expect(saved, hasLength(1), reason: t.widgetList<Text>(find.byType(Text)).map((v) => v.data).join(' | '));
    expect(saved.single, containsPair('label', 'glass wind chime'));
    expect(saved.single, containsPair('audioKind', 'sound'));
    expect(find.textContaining('made by Seed Audio via OpenRouter'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  for (final kind in ['song', 'sound']) {
    test('Studio $kind node keeps the exact catalog result', () async {
      final s = StudioSession(services: HaleyStudioServices(onlineAudio: fakeOnline),
          historyDir: () async => null);
      addTearDown(s.dispose);
      await s.load();
      final id = s.addNode('ai.audio', data: {
        'kind': kind, 'prompt': 'spring rain',
      })!;
      await s.run(fromNode: id);
      expect(requests, hasLength(1), reason: s.status);
      expect(saved.single, containsPair('label', 'spring rain'));
      expect(saved.single, containsPair('audioKind', kind));
    });

    test('owner planner $kind action keeps the exact catalog result', () async {
      final tools = HaleyMediaTools(audio: audio, onlineAudio: fakeOnline);
      final action = TaskStep.tryParse(jsonEncode({
        'action': kind == 'song' ? 'media_song_generate' : 'media_audio_generate',
        'params': {'description': 'spring rain'},
      }))!;
      final result = await HaleyAsk('make a $kind', surface: AskSurface.studio,
          source: AskSource.ownerTap).take(() => tools.run(action));
      expect(result.ok, isTrue, reason: result.note);
      expect(result.note, contains('made by ${HaleyOnlineAudio.maker(kind)}'));
      expect(requests, hasLength(1));
      expect(saved.single, containsPair('label', 'spring rain'));
      expect(saved.single, containsPair('audioKind', kind));
    });
  }
}
