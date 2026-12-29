import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_run.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(HaleyRuns.instance.resetForTest);
  tearDown(HaleyRuns.instance.resetForTest);

  test(
    'queued row stays queued, and cancelling its run cannot stop earlier work',
    () async {
      final gate = HaleyRunTurns();
      final first = HaleyRun(1, 'First', ['First']);
      final waiting = HaleyRun(2, 'Waiting', ['Waiting']);
      final holding = Completer<void>();
      final entered = Completer<void>();
      var ownStops = 0;
      var sharedStops = 0;
      var secondRan = false;
      HaleyRuns.instance.stopActive = () => sharedStops++;

      final one = gate.enter(
        first,
        first.steps.single,
        () async {
          entered.complete();
          await holding.future;
          return 'first result';
        },
        stop: () async {
          ownStops++;
        },
      );
      await entered.future;
      expect(first.steps.single.state, RunState.running);
      final two = gate.enter(waiting, waiting.steps.single, () async {
        secondRan = true;
        return 'wrong';
      });
      expect(waiting.steps.single.state, RunState.queued);
      expect(waiting.steps.single.startedAt, isNull);
      waiting.cancelRest();
      expect(waiting.steps.single.state, RunState.cancelled);
      expect(ownStops, 0);
      expect(sharedStops, 0);

      expect(first.stopStep(1), isTrue);
      expect(ownStops, 1);
      expect(sharedStops, 0);
      holding.complete();
      expect(await one, 'first result');
      expect(await two, isNull);
      expect(secondRan, isFalse);
    },
  );

  test('only the row that reaches the gate is marked running', () async {
    final gate = HaleyRunTurns();
    final one = HaleyRun(1, 'first', ['first']);
    final two = HaleyRun(2, 'second', ['second']);
    final sleep = Completer<void>();
    final entered = <String>[];
    final first = gate.enter(one, one.steps.single, () async {
      entered.add('first');
      await sleep.future;
      return 1;
    });
    final second = gate.enter(two, two.steps.single, () async {
      expect(two.steps.single.state, RunState.running);
      expect(two.steps.single.startedAt, isNotNull);
      entered.add('second');
      return 2;
    });
    await Future<void>.delayed(Duration.zero);
    expect(entered, ['first']);
    expect(two.steps.single.state, RunState.queued);
    sleep.complete();
    expect(await first, 1);
    expect(await second, 2);
    expect(entered, ['first', 'second']);
  });
  test('only fresh owner input is offered to a waiting queue step', () async {
    final runs = HaleyRuns.instance;
    final run = runs.begin('Fixture', ['Read back a fixture']);
    final step = run.steps.single;
    final awaited = runs.ask(run, step, 'Save the fixture?', const ['Yes', 'No']);
    for (final origin in [JarvisTurnOrigin.external, JarvisTurnOrigin.unknown, JarvisTurnOrigin.proactive]) {
      expect(runs.answerFromOwner('yes', origin), isFalse);
      expect(runs.answerFromOwner('no', origin), isFalse);
      expect(step.state, RunState.needsYou);
    }
    expect(runs.answerFromOwner('yes', JarvisTurnOrigin.ownerTyped), isTrue);
    expect(await awaited, 'yes');
    expect(runs.answerFromOwner('yes', JarvisTurnOrigin.ownerVoice), isFalse);
  });
}
