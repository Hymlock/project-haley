
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  for (final (name, words, url) in [
    ('literal mixed-case path and query',
      'Haley, please open the website https://example.com/Case%2FFile?Key=AbC#Part',
      'https://example.com/Case%2FFile?Key=AbC#Part'),
    ('semicolon belongs inside the address',
      'go to the website https://example.com/Foo;Token=AbC?ID=X',
      'https://example.com/Foo;Token=AbC?ID=X'),
    ('spoken dot top-level domain',
      'go to the website wikipedia dot org', 'https://wikipedia.org'),
  ]) {
    for (final wake in [false, true]) {
      test('$name: ${wake ? 'wake' : 'app'} passes one exact browser intent', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final received = <Object?>[];
        final original = HaleyStandardCommands.intentLaunchForTest;
        HaleyStandardCommands.intentLaunchForTest = (spec) async {
          expect(spec.action, 'android.intent.action.VIEW');
          received.add(spec.data);
          return true;
        };
        addTearDown(() => HaleyStandardCommands.intentLaunchForTest = original);
        if (wake) {
          await h.card(words, dispatchFromHome: true);
        } else {
          await h.screen(words);
        }
        expect(received, [url], reason: 'Android handoff must not mutate or split the address');
        expect(h.spoken, isNot(contains('turn them on')));
        expect(h.spoken, isNot(contains('Key=AbC')), reason: 'avoid reading URL query values aloud');
      });
    }
  }
}
