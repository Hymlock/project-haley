import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_vision_provider.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final photo = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==');
  final settings = SettingsService.instance;
  var unlocked = true, front = true;
  const question = 'What is on this synthetic card?';

  setUp(() async {
    unlocked = front = true;
    SharedPreferences.setMockInitialValues({});
    final keys = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('haley/secrets'), (call) async {
        final a = call.arguments as Map;
        if (call.method == 'put') {
          keys[a['name'] as String] = a['value'] as String;
          return true;
        }
        return keys[a['name']];
      },
    );
    await settings.init();
    await settings.keysLoaded;
    await settings.setProvider('openrouter');
    await settings.setBaseUrl('https://fixture.example/v1');
    await settings.setModel('regular-chat-stays');
    await settings.setApiKey('test-key');
    await settings.setOnlineAllowed(true);
    await settings.setLocalFirstPrivacyMode(false);
    await (await SharedPreferences.getInstance()).setStringList(
      HaleyVisionProvider.choiceKey, ['openrouter', 'https://fixture.example/v1', 'vision-only', 'fixture_revision_0000000'],
    );
  });

  Future<String?> run(HaleyVisionProvider provider, Future<bool> Function(HaleyVisionReview) approve) =>
      provider.describeReviewedPhoto(photo, question,
        active: () => front, unlocked: () async => unlocked, review: approve);

  test('preserve the full reviewed description and disclose an upstream length stop', () async {
    final long = 'Synthetic cobalt bird perched on a branch. ' * 100 + 'LAST FEATHER';
    for (final stop in ['stop', 'length']) {
      final via = HaleyVisionProvider(clientForPhoto: () => MockClient((_) async =>
          http.Response(jsonEncode({'choices': [
            {'message': {'content': long}, 'finish_reason': stop}
          ]}), 200)));
      final text = await run(via, (_) async => true);
      expect(text?.contains('LAST FEATHER'), isTrue);
      expect(text?.contains('cut short'), stop == 'length');
    }
  });

  test('the exact review is needed; one POST carries the visible normalized PNG', () async {
    Uint8List? approved;
    var sends = 0;
    final via = HaleyVisionProvider(clientForPhoto: () => MockClient((request) async {
      sends++;
      expect(request.method, 'POST');
      expect(request.url.toString(), 'https://fixture.example/v1/chat/completions');
      expect(request.followRedirects, false);
      expect(request.headers['Authorization'], 'Bearer test-key');
      final body = jsonDecode(request.body) as Map;
      expect(body['model'], 'vision-only');
      // The owner's reply length, not a short fixed cap (RedMagic, Dec 30: "what do you see" was cut off).
      expect(body['max_tokens'], greaterThanOrEqualTo(1024));
      final parts = (body['messages'] as List).single['content'] as List;
      expect(parts[0]['text'], question);
      expect(parts[1]['image_url']['url'], 'data:image/png;base64,${base64Encode(approved!)}');
      return http.Response('{"choices":[{"message":{"content":"A synthetic answer."}}]}', 200);
    }));
    expect(await run(via, (_) async => false), contains('Kept'));
    expect(sends, 0);
    expect(await run(via, (shown) async {
      expect(sends, 0);
      expect(shown.destination, 'https://fixture.example/v1');
      expect(shown.model, 'vision-only');
      expect(shown.question, question);
      approved = shown.photo;
      return true;
    }), 'A synthetic answer.');
    expect(sends, 1);
    expect(settings.model, 'regular-chat-stays');
  });

  test('changed picture, lock, provider and a privacy flip each cancel the review', () async {
    final via = HaleyVisionProvider(clientForPhoto: () => MockClient((_) async {
      fail('A stale approval never dispatches');
    }));
    expect(await run(via, (_) async { front = false; return true; }), contains('Nothing was sent'));
    front = true;
    expect(await run(via, (_) async { unlocked = false; return true; }), contains('Nothing was sent'));
    unlocked = true;
    expect(await run(via, (_) async {
      await settings.setLocalFirstPrivacyMode(true);
      await settings.setLocalFirstPrivacyMode(false);
      return true;
    }), contains('Nothing was sent'));
    expect(await run(via, (_) async {
      await (await SharedPreferences.getInstance()).setStringList(HaleyVisionProvider.choiceKey,
        ['openrouter', 'https://fixture.example/v1', 'vision-only', 'fixture_revision_0000001']);
      return true;
    }), contains('Nothing was sent'));
    expect(await run(via, (_) async {
      await settings.setBaseUrl('https://other.example/v1');
      return true;
    }), contains('Nothing was sent'));
  });

  test('a redirect is not followed or retried', () async {
    var tries = 0;
    final via = HaleyVisionProvider(clientForPhoto: () => MockClient((request) async {
      tries++;
      expect(request.followRedirects, false);
      return http.Response('', 307, headers: {'location': 'https://other.example'});
    }));
    expect(await run(via, (_) async => true), contains('did not retry'));
    expect(tries, 1);
  });
}
