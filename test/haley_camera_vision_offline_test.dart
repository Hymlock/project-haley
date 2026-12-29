import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/settings_service.dart';

// Camera audit, Dec 9: the camera solver, "Camera look" and the Studio camera step only ever
// asked the online provider, so offline they always failed even with Gemma's vision installed.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const vision = MethodChannel('com.local.haley/vision');
  setUp(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('haley/memory'), (_) async => {'available': 8 << 30, 'low': false}));
  tearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(vision, null));

  test('a camera picture is described by the on-phone vision model first', () async {
    SharedPreferences.setMockInitialValues({});
    Object? sent;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'ok';
      sent = (call.arguments as Map)['image'];
      return '  A green house with a purple door.  ';
    });
    final out = await AiService.instance.completeMultimodal(
        prompt: 'What is this?', base64Image: 'data:image/jpeg;base64,${base64Encode([1, 2, 3])}');
    expect(out, 'A green house with a purple door.');
    expect(sent, [1, 2, 3]);
  });

  test('an online chat setting is not approval to send this photo', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService.instance;
    const secrets = MethodChannel('haley/secrets');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(secrets, (call) async => call.method == 'get' ? null : true);
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(secrets, null));
    await settings.init();
    await settings.setProvider('openrouter');
    await settings.setBaseUrl('https://api.example.test/v1');
    await settings.setModel('fixture-chat');
    await settings.setApiKey('synthetic-key');
    await settings.setOnlineAllowed(true);
    await settings.setLocalFirstPrivacyMode(false);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vision, (call) async => 'No local picture model.');
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      return http.Response('{"choices":[{"message":{"content":"This answer used the network"}}]}', 200);
    });
    addTearDown(client.close);
    final ai = AiService.forTest(client);
    expect(ai.cloudModelAvailable, isTrue);
    await expectLater(
      ai.completeMultimodal(prompt: 'What is this?', base64Image: base64Encode([8, 3, 2])),
      throwsA(isA<AiException>()),
    );
    expect(requests, 0);
  });

  test('without the vision model it says so honestly instead of describing anything', () async {
    SharedPreferences.setMockInitialValues({});
    binding.defaultBinaryMessenger.setMockMethodCallHandler(vision, (call) async => 'The Gemma model is not on this phone.');
    await expectLater(
      AiService.instance.completeMultimodal(prompt: 'What is this?', base64Image: base64Encode([1])),
      throwsA(isA<AiException>()),
    );
  });
}
