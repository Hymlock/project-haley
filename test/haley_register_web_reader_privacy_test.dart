import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_read_aloud.dart';
import 'package:private_agent/services/settings_service.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test(
      'an explicit article summary checks the protected window before reading (wake=$wake)',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await SettingsService.instance.setOnlineAllowed(false);
        var checked = 0, raw = 0;
        h.answers['com.privateagent/accessibility.isServiceEnabled'] = (_) =>
            true;
        h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
          checked++;
          return {'status': 'secure'};
        };
        h.answers['com.privateagent/accessibility.dumpScreen'] = (_) {
          raw++;
          return const [];
        };
        const words = 'summarize this website';
        if (wake) {
          await h.card(words);
        } else {
          await h.screen(words);
        }
        expect(
          raw,
          0,
          reason: 'a protected screen never needs a raw accessibility read',
        );
        expect(checked, 1);
        final heard = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
        expect(heard, contains('screen is private'));
        expect(h.asked, isEmpty);
        expect(h.result['launch'], isNull);
      },
    );
  }

  test(
    'revoking Online while a public page is fetched does not read the late text',
    () async {
      var online = true;
      final fetch = Completer<void>();
      final reply = Completer<({bool browser, String host, String text})>();
      final narrated = <Object?>[];
      final reader = HaleyReadAloud(
        screenText: () async => 'Visible fixture sentence.',
        online: () => online,
        page: (_) {
          fetch.complete();
          return reply.future;
        },
        reader: (method, [args]) async {
          if (method == 'beginTextRead') return 15;
          if (method == 'readText') {
            narrated.add(args);
            return 'Reading the chosen text.';
          }
          return null;
        },
      );
      final reading = reader.answer('read this web page to me');
      await fetch.future;
      online = false;
      reply.complete((
        browser: true,
        host: 'synthetic.example',
        text: 'Late fixture sentence.',
      ));
      await reading;
      expect(narrated, [containsPair('text', 'Visible fixture sentence.')]);
    },
  );
}
