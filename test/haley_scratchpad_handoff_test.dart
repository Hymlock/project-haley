import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_code_scratchpad.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const words = 'open the code scratchpad';
  const channel = 'haley/code_scratchpad';

  test('scratchpad alias does not route code or a compound execution request', () {
    expect(matchOpenScratchpad(words), 'open');
    expect(matchOpenScratchpad('run code in the scratchpad'), isNull);
    expect(matchOpenScratchpad('open the code scratchpad and run it'), isNull);
  });

  test('code scratchpad opens once on each path, only in the foreground', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final calls = <String>[];
    h.answers['$channel.available'] = (args) {
      expect(args, isNull);
      calls.add('available');
      return true;
    };
    h.answers['$channel.open'] = (args) {
      expect(args, isNull);
      calls.add('open');
      return true;
    };

    await h.screen(words);
    expect(calls, ['available', 'open']);
    expect(h.spoken, contains('Opening the JavaScript scratchpad'));
    calls.clear();

    await h.card(words, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    expect(calls, isEmpty);

    await h.card(words);
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], words);
    expect(calls, isEmpty);
    await h.screen(h.result['words'] as String);
    expect(calls, ['available', 'open']);
    expect(h.spoken, contains('Run code only with the on-screen Run button'));
  });
}
