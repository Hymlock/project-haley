import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_memory.dart';

import 'support/haley_both_ways.dart';

import 'support/haley_register_memory_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test(
      '${card ? 'wake card' : 'screen'} recalls the confirmed synthetic memory',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final store = await fixtureLockerMemory();
        addTearDown(HaleyMemory.instance.resetForTest);
        const words = 'what do you remember about my locker';
        void seed() => installLockerMemory(h, store);
        if (card) {
          await h.card(words, before: seed);
        } else {
          await h.screen(words, before: seed);
        }
        expect(h.spoken, contains('blue sample box'));
        expect(store.version, 1);
      },
    );
  }
}
