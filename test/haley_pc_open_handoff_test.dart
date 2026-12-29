import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('a PC open request stays local and honest on both surfaces', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    const request = 'open this on my PC';
    await h.screen(request);
    expect(h.spoken, contains('Nothing was sent or opened'));
    for (final unlocked in [false, true]) {
      await h.card(request, unlocked: unlocked);
      expect(h.spoken, contains('Nothing was sent or opened'));
      expect(h.result['launch'], isNull);
    }
  });
}
