import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/app.dart';
import 'package:private_agent/services/haley_vision_provider.dart';
import 'package:private_agent/services/haley_wake_photo_review.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Job 13: the wake card's one-photo review. Synthetic photo, fake provider.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final photo = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==');
  final settings = SettingsService.instance;
  const question = 'What is on this synthetic card?';
  const panel = MethodChannel('haley/card_host');
  var unlocked = true, front = true, shown = true;
  var sends = 0;
  final readBacks = <String>[];
  final tokens = <String>[];
  void Function(String token)? onReadBack;

  final provider = HaleyVisionProvider(clientForPhoto: () => MockClient((request) async {
    sends++;
    final body = jsonDecode(request.body) as Map;
    expect(body['model'], 'vision-only');
    expect(((body['messages'] as List).single['content'] as List)[0]['text'], question);
    return http.Response('{"choices":[{"message":{"content":"A synthetic answer."}}]}', 200);
  }));

  setUp(() async {
    unlocked = front = shown = true;
    sends = 0;
    readBacks.clear();
    tokens.clear();
    onReadBack = null;
    HaleyWakePhotoReview.cancel();
    HaleyWakePhotoReview.wait = const Duration(seconds: 5);
    SharedPreferences.setMockInitialValues({});
    final keys = <String, String>{};
    binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/secrets'), (call) async {
      final a = call.arguments as Map;
      if (call.method == 'put') {
        keys[a['name'] as String] = a['value'] as String;
        return true;
      }
      return keys[a['name']];
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(panel, (call) async {
      if (call.method != 'photoReview') return null;
      final a = call.arguments as Map;
      readBacks.add(a['say'] as String);
      tokens.add(a['token'] as String);
      if (!shown) return false;
      final t = a['token'] as String;
      final then = onReadBack;
      if (then != null) Future(() => then(t));
      return true;
    });
    await settings.init();
    await settings.keysLoaded;
    await settings.setProvider('openrouter');
    await settings.setBaseUrl('https://fixture.example/v1');
    await settings.setApiKey('test-key');
    await settings.setOnlineAllowed(true);
    await settings.setLocalFirstPrivacyMode(false);
    await (await SharedPreferences.getInstance()).setStringList(
      HaleyVisionProvider.choiceKey, ['openrouter', 'https://fixture.example/v1', 'vision-only', 'fixture_revision_0000000'],
    );
  });

  Future<String?> ask([String q = question]) => HaleyWakePhotoReview.review(photo, q, () => front,
      provider: provider, unlockedCheck: () async => unlocked);

  // The sheet lives on the card layer's navigator; frames are pumped until the review ends.
  Future<String?> drive(WidgetTester tester, Future<String?> Function() start) async {
    var done = false;
    String? out;
    await tester.runAsync(() async {
      unawaited(start().then((v) { out = v; done = true; }));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    for (var i = 0; i < 600 && !done; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(done, isTrue);
    await tester.pump();
    return out;
  }

  Future<void> app(WidgetTester tester) =>
      tester.pumpWidget(MaterialApp(navigatorKey: PrivateAgentApp.navigatorKey, home: const SizedBox()));

  testWidgets('a yes carrying the receipt after the read-back sends exactly once', (tester) async {
    await app(tester);
    onReadBack = (t) => expect(HaleyWakePhotoReview.reply(t, true), isTrue);
    expect(await drive(tester, ask), 'A synthetic answer.');
    expect(sends, 1);
    expect(readBacks.single, contains('vision-only'));
    expect(readBacks.single, contains('may cost money'));
    // The used receipt never answers again.
    expect(HaleyWakePhotoReview.reply(tokens.single, true), isFalse);
    expect(sends, 1);
    expect(find.text('Send this photo'), findsNothing);
  });

  testWidgets('no, a wrong receipt, a double yes and a timeout send nothing extra', (tester) async {
    await app(tester);
    onReadBack = (t) => HaleyWakePhotoReview.reply(t, false);
    expect(await drive(tester, ask), contains('Kept'));
    expect(sends, 0);

    onReadBack = (t) {
      expect(HaleyWakePhotoReview.reply('not-$t', true), isFalse);
      expect(HaleyWakePhotoReview.reply(null, true), isFalse);
      expect(HaleyWakePhotoReview.reply(t, true), isTrue);
      expect(HaleyWakePhotoReview.reply(t, true), isFalse);
    };
    expect(await drive(tester, ask), 'A synthetic answer.');
    expect(sends, 1);

    HaleyWakePhotoReview.wait = const Duration(milliseconds: 100);
    onReadBack = null; // silence
    expect(await drive(tester, ask), contains('Kept'));
    expect(sends, 1);
    expect(HaleyWakePhotoReview.reply(tokens.last, true), isFalse);
    expect(sends, 1);
  });

  testWidgets('no sheet on screen: no read-back and nothing to approve', (tester) async {
    // No card layer navigator mounted.
    expect(await drive(tester, ask), contains('Kept'));
    expect(readBacks, isEmpty);
    expect(HaleyWakePhotoReview.pendingToken, isNull);
    expect(sends, 0);
  });

  testWidgets('a newer request retires the open review and it never revives', (tester) async {
    await app(tester);
    final outs = <int, String?>{};
    Future<void> frames(bool Function() until) async {
      for (var i = 0; i < 300 && !until(); i++) {
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
    }
    await tester.runAsync(() async { unawaited(ask().then((v) => outs[1] = v)); });
    await frames(() => readBacks.isNotEmpty);
    final old = tokens.single;
    onReadBack = (t) => HaleyWakePhotoReview.reply(t, true);
    await tester.runAsync(() async { unawaited(ask().then((v) => outs[2] = v)); });
    await frames(() => outs.length == 2);
    expect(outs[1], contains('Kept'));
    expect(outs[2], 'A synthetic answer.');
    expect(HaleyWakePhotoReview.reply(old, true), isFalse);
    expect(sends, 1);
  });

  testWidgets('lock, a closed card or a hidden panel after the read-back sends nothing', (tester) async {
    await app(tester);
    onReadBack = (t) { unlocked = false; HaleyWakePhotoReview.reply(t, true); };
    expect(await drive(tester, ask), contains('Nothing was sent'));
    unlocked = true;
    onReadBack = (t) { front = false; HaleyWakePhotoReview.reply(t, true); };
    expect(await drive(tester, ask), anyOf(isNull, contains('Kept'), contains('Nothing was sent')));
    front = true;
    shown = false;
    onReadBack = null;
    expect(await drive(tester, ask), contains('Kept'));
    expect(HaleyWakePhotoReview.pendingToken, isNull);
    expect(sends, 0);
  });

  testWidgets('several steps at once, Privacy on or Online off never offer the review', (tester) async {
    await app(tester);
    expect(await drive(tester, () => ask('What is in this photo, then turn on the flashlight')), isNull);
    await tester.runAsync(() => settings.setLocalFirstPrivacyMode(true));
    expect(await drive(tester, ask), isNull);
    await tester.runAsync(() async {
      await settings.setLocalFirstPrivacyMode(false);
      await settings.setOnlineAllowed(false);
    });
    expect(await drive(tester, ask), isNull);
    expect(readBacks, isEmpty);
    expect(sends, 0);
  });

  testWidgets('the sheet shows the exact photo before the read-back, and its tap sends once', (tester) async {
    await app(tester);
    var sheetFirst = false;
    onReadBack = (_) => sheetFirst = find.text('Send this photo').evaluate().isNotEmpty;
    var done = false;
    String? out;
    await tester.runAsync(() async {
      unawaited(ask().then((v) { out = v; done = true; }));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    for (var i = 0; i < 300 && readBacks.isEmpty; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester.pump();
    expect(sheetFirst, isTrue);
    expect(find.text(question), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(sends, 0);
    await tester.tap(find.text('Send this photo'));
    for (var i = 0; i < 300 && !done; i++) {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(out, 'A synthetic answer.');
    expect(sends, 1);
    expect(HaleyWakePhotoReview.reply(tokens.single, true), isFalse);
    expect(sends, 1);
  });
}
