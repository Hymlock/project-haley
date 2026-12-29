import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_multi_request.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final words in ['brain dump', 'do several things in one go', 'I have a bunch of things to do']) {
    test('both surfaces offer the queue for $words without starting a job', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      await h.card(words);
      final told = h.spoken;
      expect(told, contains('queue card'));
      expect(h.result['handled'], isTrue);
      expect(h.result['launch'], isNull);
      expect(h.result['working'], isNot(true));
      await h.screen(words);
      expect(h.spoken, told);
    });
  }

  test('the help pattern does not absorb a real list or a how-to question', () {
    expect(HaleyMultiRequest.helpOnly('brain dump: tell me the time and then tell me a joke'), isFalse);
    expect(HaleyMultiRequest.helpOnly('how does multitasking work'), isFalse);
  });
}
