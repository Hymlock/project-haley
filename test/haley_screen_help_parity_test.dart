import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_screen_help.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test(
      '${card ? "card" : "app"} uses current controls without a model',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        addTearDown(HaleyScreenHelp.close);
        final go = card ? h.card : h.screen;
        var scans = 0;
        h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
          scans++;
          return {
            'status': 'ok',
            'flags': ['down'],
            'controls': [
              for (final name in [
                'Search',
                'Menu',
                'Share',
                'Bookmarks',
                'Tabs',
                'History',
              ])
                {'role': 'button', 'name': name},
            ],
          };
        };
        for (final said in [
          'what can I do on this screen',
          'what else',
          'what are my options',
          'more',
          'help me with this screen',
          'what can you do on this page',
        ]) {
          final before = scans;
          final watch = Stopwatch()..start();
          await go(said);
          expect(scans, before + 1, reason: '$said -> ${h.spoken} ${h.trace}');
          expect(h.spoken, contains('tap Search'));
          expect(HaleyScreenHelp.card.value, contains('tap History'));
          if (said == 'more' || said == 'what else') {
            expect(h.spoken, contains('tap History'));
          }
          expect(watch.elapsedMilliseconds, lessThan(3000));
          expect(h.asked, isEmpty);
          // ignore: avoid_print
          print('$said (${watch.elapsedMilliseconds} ms) ${h.spoken}');
        }
      },
    );
  }
}
