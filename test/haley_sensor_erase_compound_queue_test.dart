import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_run.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final erase in ['restart light and erase its history', 'delete my sensor record']) {
    test('a mixed request does not arm a sensor erase: $erase', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      addTearDown(HaleyQuestions.instance.clear);
      final operations = <String>[];
      h.answers['haley/sensor_record.restartSensorReading'] = (_) {
        operations.add('one');
        return 'blocked fixture';
      };
      h.answers['haley/sensor_record.forget'] = (_) {
        operations.add('all');
        return null;
      };
      final words = 'brain dump: $erase; what time is it';
      Future<void> onScreen() async { await h.screen(words, fresh: false); }
      Future<void> onWake() async {
        await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
            .take(() => h.card(words, fresh: false, dispatchFromHome: true));
      }

      for (final run in [onScreen, onWake]) {
        HaleyRuns.instance.resetForTest();
        HaleyQuestions.instance.clear();
        await run();
        final row = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
        for (var i = 0; !row.over && i < 100; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(HaleyQuestions.instance.current?.owner, isNot('sensors'));
        expect(row.steps.last.state, RunState.done);
        expect(row.steps.first.note, contains('Ask separately'));
        expect(operations, isEmpty);
      }
    });
  }
}

