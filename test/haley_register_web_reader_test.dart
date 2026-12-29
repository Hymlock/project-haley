import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_web_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test('${card ? 'wake card' : 'screen'} reads the displayed web page locally', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final read = <Object?>[];
      seedWebReader(h, read);
      final go = card ? h.card : h.screen;
      await go('read this web page to me');
      expect(read, [containsPair('text', 'The train museum opens at ten.')],
          reason: '${h.spoken} ${h.trace}');
      expect(h.spoken, contains('Reading the screen'));
    });
    test('${card ? 'wake card' : 'screen'} opens the exact offline continuous page reader', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final trace = <Object?>[];
      h.answers.addAll({
        'haley/reader.beginTextRead': (_) => 963,
        'haley/reader.readScreenPage': (args) {
          trace.add(args);
          return {'status': 'started', 'reply': 'Reading the readable text on the page from here.'};
        },
        'haley/reader.status': (_) => {'active': true},
        'haley/reader.books': (_) => [],
        'haley/reader.releaseTextRead': (_) => null,
      });
      await (card ? h.card : h.screen)('read this whole page aloud');
      expect(trace, [963], reason: '${h.spoken} ${h.trace}');
      expect(h.spoken, contains('Reading the readable text on the page from here'));
    });
  }
}
