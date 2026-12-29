import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_screen_only.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final mock =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const screen = MethodChannel('com.privateagent/accessibility');
  const chat = MethodChannel('com.local.haley/embedded_chat');

  test(
    'screen summary accepts direct requests, not instructions quoted inside a note',
    () {
      for (final request in [
        'Summarize this screen.',
        'summarize screen',
        'Read this article',
        'what is on my screen',
      ]) {
        expect(
          HaleyScreenOnly.wantsScreenSummary(request),
          isTrue,
          reason: request,
        );
      }
      expect(
        HaleyScreenOnly.wantsScreenSummary(
          'Write down "summarize this screen"',
        ),
        isFalse,
      );
    },
  );

  test(
    'card summarizes once on-device; password and results after locking stay out',
    () async {
      SharedPreferences.setMockInitialValues({});
      final had = HaleyHeadlessTurn.cardUnlocked;
      var reads = 0;
      var models = 0;
      final read = Completer<void>();
      final finish = Completer<String>();
      mock.setMockMethodCallHandler(screen, (call) async {
        if (call.method != 'screenHelp') return null;
        expect((call.arguments as Map)['readText'], true);
        reads++;
        return {'status': 'ok', 'window': '1:fixture',
          'text': 'A fixture article about bird habitats.'};
      });
      mock.setMockMethodCallHandler(chat, (call) async {
        if (call.method != 'chat') return null;
        models++;
        expect('${call.arguments}', contains('bird habitats'));
        expect('${call.arguments}', isNot(contains('password sentinel')));
        if (models == 1) return 'A field guide describes bird habitats.';
        read.complete();
        return finish.future;
      });
      addTearDown(() {
        HaleyHeadlessTurn.cardUnlocked = had;
        mock.setMockMethodCallHandler(screen, null);
        mock.setMockMethodCallHandler(chat, null);
      });
      final card = HaleyHeadlessTurn();
      HaleyHeadlessTurn.cardUnlocked = false;
      final locked = await card.run('summarize this screen');
      expect(locked['spoken'], contains('Unlock'));
      expect(reads, 0);
      HaleyHeadlessTurn.cardUnlocked = true;
      final ok = await card.run('summarize this screen');
      expect(ok['spoken'], 'A field guide describes bird habitats.');
      expect(ok['launch'], isNull);
      expect(reads, 2);
      final delayed = card.run('summarize this screen');
      await read.future.timeout(const Duration(seconds: 3));
      HaleyHeadlessTurn.cardUnlocked = false;
      finish.complete('A private stale result');
      expect(
        (await delayed)['spoken'],
        isNot(contains('private stale result')),
      );
      expect((reads, models), (3, 2));
    },
  );
}
