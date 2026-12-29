import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';

const manual = 'Enter the key only in Model selection';
const fake = 'synthetic-credential-marker';
const setting = 'change my Grok API key';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late HaleyBothWays h;
  late List<String> rows;
  late int writes;
  setUp(() async {
    h = await HaleyBothWays.start(binding, standIn: false);
    await SettingsService.instance.setOnlineAllowed(false);
    rows = <String>[];
    writes = 0;
    final previous = HaleyAccountRoute.showService;
    HaleyAccountRoute.showService = (row) async => rows.add(row);
    h.answers['haley/secrets.put'] = (_) {
      writes++;
      return false;
    };
    addTearDown(() {
      HaleyAccountRoute.showService = previous;
      HaleyAccountRoute.instance.clearContext();
    });
  });

  test(
    'exact named provider wake handoff opens only its local review while Online is off',
    () async {
      await h.card(setting, unlocked: false);
      expect(h.result['launch'], isNull);
      expect(rows, isEmpty);
      await h.card(setting);
      expect((h.result['launch'], h.result['words']), ('haley-app', setting));
      expect(rows, isEmpty);
      await h.screen(h.result['words']! as String);
      expect(rows, ['service:xai']);
      expect(h.spoken, isEmpty);
      expect(h.spokenLocally, contains('Model selection'));
      expect(SettingsService.instance.onlineAllowed, isFalse);
      expect(writes, 0);
    },
  );

  for (final wake in [false, true]) {
    test(
      'explicit key payload does not reach chat, Settings or visible history (wake=$wake)',
      () async {
        const words = 'set my Grok API key to $fake';
        if (wake) {
          await h.card(words, dispatchFromHome: true);
          expect(h.result['privateRead'], true);
          expect(h.spoken, contains(manual));
        } else {
          await h.screen(words);
          expect(h.spokenLocally, contains(manual));
          expect(JarvisService.instance.lastReplyPrivate, true);
          expect(h.spoken, isNot(contains(fake)));
        }
        expect(JarvisService.instance.lastUserSpeech, isNot(contains(fake)));
        expect(h.asked, isEmpty);
        expect(h.result.toString(), isNot(contains(fake)));
        expect(rows, isEmpty);
        expect(writes, 0);
        expect(SettingsService.instance.onlineAllowed, isFalse);
      },
    );
  }

  test(
    'a pasted provider key never becomes a queued task or reaches a remote route',
    () async {
      const words = 'set my Grok API key to $fake and then tell me the time';
      await h.card(words, dispatchFromHome: true);
      expect(h.result['privateRead'], true);
      expect(
        HaleyRuns.instance.runs.map((run) => run.toJson()).toString(),
        isNot(contains(fake)),
      );
      expect(await HaleyHeadlessTurn.answerInPlace(words), contains(manual));
      await JarvisService.instance.processCommand(
        words,
        origin: JarvisTurnOrigin.external,
        source: AskSource.ownerRemote,
      );
      expect(JarvisService.instance.lastUserSpeech, isNot(contains(fake)));
      expect(rows, isEmpty);
      expect(writes, 0);
      expect(h.asked, isEmpty);
    },
  );
}
