import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/smart_home_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

SmartHomeService get home => SmartHomeService.instance;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = SettingsService.instance;

  Future<void> setup() async {
    SharedPreferences.setMockInitialValues({'smart_home_enabled': true, 'smart_home_ha_url': 'http://192.168.30.10:8123'});
    await settings.init();
    await settings.reread();
    addTearDown(() => home.clientForTest = null);
  }

  test('switching a hub during the old state read cannot dispatch the queued action', () async {
    await setup();
    final read = Completer<void>();
    final resume = Completer<void>();
    final submitted = <Uri>[];
    home.clientForTest = MockClient((request) async {
      if (request.method != 'GET') {
        submitted.add(request.url);
        return http.Response('{}', 503);
      }
      read.complete();
      await resume.future;
      return http.Response(jsonEncode({'entity_id': 'light.fixture', 'state': 'off', 'attributes': {}}), 200);
    });
    final action = HaleyUndo.asOne(() => home.turnOn(entityId: 'light.fixture'));
    await read.future.timeout(const Duration(seconds: 3));
    await settings.setHomeAssistantUrl('http://192.168.30.11:8123');
    resume.complete();
    expect(await action, isFalse);
    expect(submitted, isEmpty);
  });


  test('revoked local permission during a state read prevents the queued write', () async {
    await setup();
    const local = MethodChannel('haley/local_network');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bool grant = true;
    bus.setMockMethodCallHandler(local, (call) async => grant);
    addTearDown(() => bus.setMockMethodCallHandler(local, null));
    final read = Completer<void>();
    final resume = Completer<void>();
    final posts = <Uri>[];
    home.clientForTest = MockClient((request) async {
      if (request.method != 'GET') {
        posts.add(request.url);
        return http.Response('{}', 200);
      }
      if (!read.isCompleted) read.complete();
      await resume.future;
      return http.Response(jsonEncode({'entity_id': 'light.fixture', 'state': 'on',
        'attributes': <String, Object>{}}), 200);
    });
    final action = HaleyUndo.asOne(() => home.turnOff(entityId: 'light.fixture'));
    await read.future.timeout(const Duration(seconds: 3));
    grant = false;
    resume.complete();
    expect(await action, isFalse);
    expect(posts, isEmpty);
  });

  test('changing the selected hub never sends the earlier hub credential to it', () async {
    await setup();
    const secret = MethodChannel('haley/secrets');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? sealed;
    messenger.setMockMethodCallHandler(secret, (call) async {
      final args = call.arguments as Map;
      if (args['name'] != 'home_assistant_token') return null;
      if (call.method == 'get') return sealed;
      if (call.method == 'put' || call.method == 'writeHomeAccess') {
        if (args['checked'] == true && sealed != args['expected']) return false;
        sealed = args['value'] as String;
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secret, null));
    final requests = <(String, String?)>[];
    home.clientForTest = MockClient((request) async {
      requests.add((request.url.host, request.headers['authorization'] ?? request.headers['Authorization']));
      return http.Response('{}', 200);
    });

    expect(await settings.setHomeAssistantToken('synthetic-home-a'), isTrue);
    expect(await home.turnOn(entityId: 'light.fixture'), isTrue);
    expect(requests.last, ('192.168.30.10', 'Bearer synthetic-home-a'));
    await settings.setHomeAssistantUrl('http://192.168.30.11:8123');
    await home.turnOn(entityId: 'light.fixture');
    expect(requests.where((r) => r.$1 == '192.168.30.11' && r.$2 != null), isEmpty,
        reason: 'The first hub credential may only stay with the selected address it was supplied for.');
    expect(await settings.setHomeAssistantToken('synthetic-home-b'), isTrue);
    expect(await home.turnOn(entityId: 'light.fixture'), isTrue);
    expect(requests.last, ('192.168.30.11', 'Bearer synthetic-home-b'));

    final inFlight = Completer<void>(), answer = Completer<http.Response>();
    home.clientForTest = MockClient((request) {
      inFlight.complete();
      return answer.future;
    });
    final pending = home.turnOn(entityId: 'light.fixture');
    await inFlight.future.timeout(const Duration(seconds: 3));
    expect(await settings.setHomeAssistantToken('synthetic-home-b-rotated'), isTrue);
    answer.complete(http.Response('{}', 200));
    expect(await pending, isFalse, reason: 'An older accepted request is not confirmation under newly saved credentials.');
  });

  test('the legacy credential stays with the original hub during guarded migration', () async {
    await setup();
    const secret = MethodChannel('haley/secrets');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? sealed = 'synthetic-legacy';
    final migrations = <Object?>[];
    messenger.setMockMethodCallHandler(secret, (call) async {
      final args = call.arguments as Map;
      if (args['name'] != 'home_assistant_token') return null;
      if (call.method == 'get') return sealed;
      if (call.method == 'writeHomeAccess') {
        migrations.add(args['expected']);
        if (args['checked'] != true || args['expected'] != sealed) return false;
        sealed = args['value'] as String;
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secret, null));
    expect(await settings.loadHomeAssistantToken(), 'synthetic-legacy');
    expect(migrations, ['synthetic-legacy']);
    expect(await settings.setHomeAssistantUrl('http://192.168.30.11:8123'), isTrue);
    expect(await settings.loadHomeAssistantToken(), isEmpty);
    expect(await settings.setHomeAssistantUrl('http://192.168.30.10:8123/'), isTrue);
    expect(await settings.loadHomeAssistantToken(), 'synthetic-legacy');
  });

  test('a state-changing hub request does not follow a redirect', () async {
    await setup();
    final submitted = <(Uri, bool)>[];
    home.clientForTest = MockClient((request) async {
      submitted.add((request.url, request.followRedirects));
      return http.Response('', 307, headers: {'location': 'https://other.example/api/service'});
    });
    expect(await home.turnOn(entityId: 'light.fixture'), isFalse);
    expect(submitted, [(Uri.parse('http://192.168.30.10:8123/api/services/light/turn_on'), false)]);
  });
}
