import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_telegram_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'pairing offers the existing Telegram settings without pairing',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      expect(HaleyAccountRoute.instance.wants('do not pair Telegram'), isFalse);
      final fixture = RegisterTelegramFixture();
      await h.card(sampleTelegramPair, before: fixture.seed);
      fixture.verify(h, wake: true);
      final handoff = h.result['words'] as String;
      await h.screen(handoff, before: fixture.seed);
      fixture.verify(h, wake: false);
    },
  );
}
