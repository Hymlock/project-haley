import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('asking current speed reads only the on-demand phone speed on app and wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var reads = 0;
    h.answers['com.local.haley/location.speed'] = (_) {
      reads++;
      return {'status': 'ok', 'mps': 10};
    };
    h.answers['com.local.haley/location.fix'] = (_) =>
        throw StateError('A speed query does not need to bring coordinates into Dart');
    Future<void> askCard(String words) async {
      await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
          .take(() => h.card(words, dispatchFromHome: true));
    }
    for (final ask in [h.screen, askCard]) {
      await ask('How fast am I going?');
      expect(h.spoken, 'The phone GPS estimates about 22 mph (36 km/h).');
      expect(h.asked, isEmpty);
      expect(h.trace, isNot(contains('com.local.haley/location.fix')));
    }
    final beforeLock = reads;
    expect(beforeLock, 2);
    await h.card('How fast am I going?', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(reads, beforeLock);

    h.answers['com.local.haley/location.speed'] = (_) => {'status': 'timeout'};
    await h.screen('How fast am I going?');
    expect(h.spoken, 'I could not get a fresh GPS speed just now.');
    expect(h.asked, isEmpty);
    h.answers['com.local.haley/location.speed'] = (_) => {'status': 'denied'};
    await askCard('How fast am I going?');
    expect(h.spoken, 'I need precise Location permission to check GPS speed.');
    expect(h.trace, isNot(contains('com.local.haley/location.fix')));
  });
}
