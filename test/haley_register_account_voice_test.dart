import 'package:flutter_test/flutter_test.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final words in [
    'connect my google account',
    'find the budget in my drive',
    'my youtube playlists',
    'connect Haley to Todoist',
  ]) {
    test('both surfaces handle disabled connections: $words', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      await h.card(words);
      final card = h.spoken;
      expect(
        card,
        anyOf(contains('Online accounts'), contains('Online features are off')),
      );
      await h.screen(words);
      expect(
        h.spoken,
        isEmpty,
        reason: 'account response remains out of transcript',
      );
      expect(
        h.spokenLocally,
        anyOf(contains('Online accounts'), contains('Online features are off')),
      );
      expect(
        h.trace.where((t) => t.startsWith('com.local.haley/embedded_chat')),
        isEmpty,
      );
    });
  }
}
