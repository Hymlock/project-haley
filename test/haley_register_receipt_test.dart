import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_receipt_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    final side = card ? 'wake card' : 'screen';
    test('$side charts the open receipt', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final fixture = RegisterReceiptFixture();
      final go = card ? h.card : h.screen;
      await go(sampleReceiptRequest, before: () => fixture.seed(h));
      await fixture.verify(side);
    });
  }
}
