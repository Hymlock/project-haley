import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_telegram_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Telegram unlock handoff opens only local settings without enabling Online',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final settings = SettingsService.instance;
      await settings.setOnlineAllowed(false);
      await h.card(sampleTelegramPair, unlocked: false);
      expect(h.result['launch'], isNull);
      final fixture = RegisterTelegramFixture()..seed();
      await h.card(sampleTelegramPair);
      expect(fixture.verify(h, wake: true), 'telegram-setup-handoff');
      fixture.seed();
      await h.screen(sampleTelegramPair);
      expect(fixture.verify(h, wake: false), 'telegram-setup-handoff');
      expect(settings.onlineAllowed, isFalse);
    },
  );

  for (final wake in [false, true]) {
    test(
      'Telegram bot credential entry stays out of chat and jobs (wake=$wake)',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await SettingsService.instance.setOnlineAllowed(false);
        const marker = 'fake-telegram-value';
        const words =
            'set my Telegram bot token to $marker and then tell me the time';
        var writes = 0, destinations = 0;
        final prev = HaleyAccountRoute.showService;
        HaleyAccountRoute.showService = (_) async {
          destinations++;
        };
        h.answers['haley/secrets.put'] = (_) {
          writes++;
          return false;
        };
        addTearDown(() {
          HaleyAccountRoute.showService = prev;
        });
        if (wake) {
          await h.card(words, dispatchFromHome: true);
          expect(h.result['privateRead'], true);
          expect(h.spoken, contains('Connected accounts'));
        } else {
          await h.screen(words);
          expect(JarvisService.instance.lastReplyPrivate, isTrue);
          expect(h.spokenLocally, contains('Connected accounts'));
        }
        await JarvisService.instance.processCommand(
          words,
          origin: JarvisTurnOrigin.external,
          source: AskSource.ownerRemote,
        );
        expect(h.asked, isEmpty);
        expect(
          HaleyRuns.instance.runs.map((run) => run.toJson()).toString(),
          isNot(contains(marker)),
        );
        expect(h.result.toString(), isNot(contains(marker)));
        expect(JarvisService.instance.lastUserSpeech, isNot(contains(marker)));
        expect(SettingsService.instance.onlineAllowed, isFalse);
        expect((writes, destinations), (0, 0));
      },
    );
  }
}
