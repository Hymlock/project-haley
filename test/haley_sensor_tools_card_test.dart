import 'package:flutter_test/flutter_test.dart';
import 'support/haley_both_ways.dart';

/// B34: on the wake card a tool's name brings Haley's own page forward, like the compass;
/// "open the light check" is never a smart-home light.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('the tool pages come forward from the wake card', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    for (final words in ['open the light check', 'open the altimeter', 'open ready-made uses']) {
      await h.card(words);
      expect(h.result['launch'], 'haley-app', reason: '$words: ${h.spoken}');
      expect(h.spoken, isNot(contains('Home Assistant')), reason: words);
    }
  });
}
