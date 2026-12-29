import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_book_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test('${card ? 'wake card' : 'screen'} opens the named book in the native reader', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final read = <Object?>[];
      final go = card ? h.card : h.screen;
      await go(sampleBookRequest, before: () => seedBookReader(h, read));
      verifyBookReader(h, read, card ? 'wake card' : 'screen');
    });
  }
}
