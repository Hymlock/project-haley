import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/hermes_evolution_service.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('provider and endpoint requests do not attach private profile notes', () async {
    const secrets = MethodChannel('haley/secrets');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(secrets, (call) async =>
        call.method == 'get' ? 'mock-provider-key' : true);
    addTearDown(() => messenger.setMockMethodCallHandler(secrets, null));
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'ai_provider': 'openai',
    });
    final settings = SettingsService.instance;
    await settings.init();
    await settings.refresh();

    final hermes = HermesEvolutionService.instance;
    await hermes.init();
    const notes = ['Private identity fixture.', 'Private owner fixture.', 'Private workflow fixture.'];
    await hermes.updateSoul(notes[0]);
    await hermes.updateUser(notes[1]);
    await hermes.updateAgent(notes[2]);
    addTearDown(hermes.resetAll);

    final received = <Map<String, dynamic>>[];
    final mock = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      received.add(body);
      if (body['stream'] == true) {
        return http.Response('data: {"choices":[{"delta":{"content":"ok"}}]}\n'
            'data: [DONE]\n', 200, headers: {'content-type': 'text/event-stream'});
      }
      return http.Response(jsonEncode({
        'choices': [
          {'message': {'content': '{"type":"chat","spoken":"ok"}'}},
        ],
      }), 200, headers: {'content-type': 'application/json'});
    });
    addTearDown(mock.close);
    final ai = AiService.forTest(mock)
      ..routeModelForTest = (() async => 'online');
    for (final separateSystemPrompt in [true, false]) {
      await settings.setUseSystemPrompt(separateSystemPrompt);
      expect(await ai.chatStream(message: 'Explain a quasar', history: const [
        {'role': 'user', 'content': 'Private earlier request fixture.'},
        {'role': 'assistant', 'content': 'Private earlier answer fixture.'},
      ]).join(), 'ok');
      expect(await ai.plainRoute(
        system: 'Choose a listed shared route.',
        message: 'Hello',
        phone: () async => false,
      ), contains('"type":"chat"'));
      expect(await ai.complete(goal: 'Read the demo label', screenDescription: 'Demo label'),
          contains('"type":"chat"'));
    }

    expect(received, hasLength(6));
    for (final body in received) {
      final messages = jsonEncode(body['messages']);
      expect(messages, isNot(contains('Private earlier')));
      for (final note in notes) {
        expect(messages, isNot(contains(note)));
      }
    }
  });
  test('agent and chat requests do not send pre-reload loopback memory to a new remote endpoint', () async {
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'ai_provider': 'ollama',
      'ai_base_url': 'http://127.0.0.1:11434/v1',
    });
    final settings = SettingsService.instance;
    await settings.init();
    await settings.refresh();
    final mem = await OwnerMemory.openBackend(FakeMemoryBackend());
    expect(await mem.commitChanges(source: MemorySource.ownerTyped, upserts: [
      (subject: 'dentist', value: 'private-fact-fixture', kind: MemoryKind.fact, source: 'test'),
    ]), isNull);
    final hub = HaleyMemory.instance;
    hub.useForTest(() async => mem);
    addTearDown(() => hub.useForTest(() async => null));
    expect(await hub.prepare('Where is my dentist?'), contains('private-fact-fixture'));
    final sent = <http.Request>[];
    final mock = MockClient((request) async {
      sent.add(request);
      if ((jsonDecode(request.body) as Map)['stream'] == true) {
        return http.Response('data: {"choices":[{"delta":{"content":"ok"}}]}\n'
            'data: [DONE]\n', 200);
      }
      return http.Response('{"choices":[{"message":{"content":"ok"}}]}', 200);
    });
    addTearDown(mock.close);
    final ai = AiService.forTest(mock);
    expect(await ai.complete(goal: 'Read the label', screenDescription: 'Label'), 'ok');
    expect(sent.single.body, contains('private-fact-fixture'));
    // Other engine saved a new endpoint. This engine has not reloaded yet.
    await SharedPreferencesStorePlatform.instance.setValue(
        'String', 'flutter.ai_base_url', 'https://provider.invalid/v1');
    expect(ai.memoryStaysOnPhone, isTrue);
    expect(await ai.complete(goal: 'Read the label', screenDescription: 'Label'), 'ok');
    expect(sent.last.url.host, 'provider.invalid');
    expect(sent.last.body, isNot(contains('private-fact-fixture')));
    await settings.setBaseUrl('http://127.0.0.1:11434/v1');
    await SharedPreferencesStorePlatform.instance.setValue(
        'String', 'flutter.ai_base_url', 'https://provider.invalid/v1');
    expect(ai.memoryStaysOnPhone, isTrue);
    expect(await ai.chatStream(message: 'Read the label').join(), 'ok');
    expect(sent.last.url.host, 'provider.invalid');
    expect(sent.last.body, isNot(contains('private-fact-fixture')));

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await settings.setBaseUrl('http://127.0.0.1:11434/v1');
    await SharedPreferencesStorePlatform.instance.setValue(
        'String', 'flutter.ai_base_url', 'https://provider.invalid/v1');
    expect(ai.memoryStaysOnPhone, isTrue);
    expect(await ai.chat(message: 'Read the label'), 'ok');
    expect(sent.last.url.host, 'provider.invalid');
    expect(sent.last.body, isNot(contains('private-fact-fixture')));
    expect(sent.length, 4);
  });

  test('the streamed reply stops when online is revoked between chunks', () async {
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true, 'ai_provider': 'ollama',
      'ai_base_url': 'https://provider.invalid/v1',
    });
    final settings = SettingsService.instance;
    await settings.init();
    await settings.refresh();
    Stream<List<int>> body() async* {
      yield utf8.encode('data: {"choices":[{"delta":{"content":"first"}}]}\n');
      await settings.setOnlineAllowed(false);
      yield utf8.encode('data: {"choices":[{"delta":{"content":"late"}}]}\n'
          'data: [DONE]\n');
    }

    final client = MockClient.streaming((request, requestBody) async {
      await requestBody.drain<void>();
      return http.StreamedResponse(body(), 200);
    });
    addTearDown(client.close);
    final ai = AiService.forTest(client);
    await expectLater(ai.chatStream(message: 'Explain a quasar'), emitsInOrder([
      'first', emitsError(isA<AiException>()), emitsDone,
    ]));
  });

  test('local-first provider transport admits only numeric loopback and does not follow redirects', () async {
    SharedPreferences.setMockInitialValues({
      'haley_online_allowed': true,
      'local_first_privacy_mode': true,
      'ai_provider': 'ollama',
      'ai_base_url': 'https://provider.invalid/v1',
    });
    final settings = SettingsService.instance;
    await settings.init();
    await settings.refresh();
    final requests = <http.Request>[];
    final mock = MockClient((request) async {
      requests.add(request);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      if (body['stream'] == true) {
        return http.Response('data: {"choices":[{"delta":{"content":"ok"}}]}\n'
            'data: [DONE]\n', 200, headers: {'content-type': 'text/event-stream'});
      }
      return http.Response('{"choices":[{"message":{"content":"ok"}}]}', 200);
    });
    addTearDown(mock.close);
    final ai = AiService.forTest(mock);

    expect(ai.memoryStaysOnPhone, isFalse);
    expect(ai.cloudModelAvailable, isFalse);
    await expectLater(ai.complete(goal: 'Read the demo label', screenDescription: 'Demo label'),
        throwsA(isA<AiException>()));
    expect(requests, isEmpty);

    for (final base in ['http://127.0.0.1:11434/v1', 'http://[::1]:11434/v1']) {
      await settings.setBaseUrl(base);
      expect(ai.memoryStaysOnPhone, isTrue);
      expect(ai.cloudModelAvailable, isTrue);
      expect(await ai.complete(goal: 'Read the demo label', screenDescription: 'Demo label'), 'ok');
      expect(await ai.chatStream(message: 'Hello').join(), 'ok');
    }
    expect(requests, hasLength(4));
    expect(requests.every((request) => !request.followRedirects), isTrue);
  });
}