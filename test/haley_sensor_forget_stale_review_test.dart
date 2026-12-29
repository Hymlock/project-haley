import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_questions.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test('unrelated input cancels a whole-record erase review (wake: $wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      var writes = 0;
      h.answers['haley/sensor_record.forget'] = (_) { writes++; return 1; };
      h.answers['com.local.haley/device_facts.answer'] = (_) => null;
      final prompts = HaleyQuestions.instance;
      addTearDown(prompts.clear);
      Future<void> input(String words) async {
        if (!wake) {
          await h.screen(words, fresh: false);
        } else {
          await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
              .take(() => h.card(words, fresh: false, dispatchFromHome: true));
        }
      }

      await input('delete my sensor record');
      expect(h.spoken, contains('Delete everything in the sensor record?'));
      expect(writes, 0);
      await input("What's my IP address?");
      final afterOther = prompts.current?.owner;
      await input('yes');
      expect(writes, 0, reason: 'a later yes must not use an abandoned review');
      expect(afterOther, isNot('sensors'));

      await input('delete my sensor record');
      expect(h.spoken, contains('Delete everything in the sensor record?'));
      await input('yes');
      expect(writes, 1, reason: 'a fresh confirmation remains usable');
      await input('yes');
      expect(writes, 1, reason: 'a confirmation is never reusable');
    });
  }
}

