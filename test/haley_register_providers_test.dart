import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_providers_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'provider setup opens Model selection without connecting anything',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      expect(
        HaleyAccountRoute.instance.wants(
          'do not connect an online model provider',
        ),
        false,
      );
      expect(HaleyAccountRoute.instance.whole(sampleProviderSetup), true);
      final fixture = RegisterProviderSetup();
      await h.card(sampleProviderSetup, before: fixture.seed);
      fixture.verify(h, wake: true);
      final handoff = h.result['words'] as String;
      await h.screen(handoff, before: fixture.seed);
      fixture.verify(h, wake: false);
    },
  );
}
