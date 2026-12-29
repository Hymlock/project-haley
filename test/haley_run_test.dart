import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/widgets/haley_run_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyRuns.instance.resetForTest();
  });

  test('the card rule: several tasks, overlapping jobs, or one job of 30 s or more', () {
    fakeAsync((clock) {
      final runs = HaleyRuns.instance;
      final two = runs.begin('a and b', ['turn on the torch', 'what time is it'], expected: const Duration(seconds: 2));
      expect(two.shown, isTrue, reason: 'several tasks in one request always get a card');
      for (final s in two.steps) {
        s.state = RunState.done;
      }
      two.touch();

      final one = runs.begin('one thing', ['open settings'], expected: const Duration(seconds: 1));
      expect(one.shown, isFalse);
      clock.elapse(const Duration(seconds: 20));
      expect(one.shown, isFalse, reason: 'one job under 30 s gets no card');
      clock.elapse(const Duration(seconds: 11));
      expect(one.shown, isTrue, reason: 'still going after 30 s');
      one.steps.single.state = RunState.done;
      one.touch();

      final long = runs.begin('a picture', ['make a picture of a cow'], expected: const Duration(seconds: 110));
      expect(long.shown, isTrue);
      long.steps.single.state = RunState.done;
      long.touch();

      final first = runs.begin('a sound', ['make a beep'], expected: const Duration(seconds: 3));
      expect(first.shown, isFalse);
      final second = runs.begin('another', ['make a chime'], expected: const Duration(seconds: 3));
      expect(second.shown, isTrue, reason: 'a new job while another is working');
      expect(first.shown, isTrue, reason: 'the earlier job joins the queue card');

      first.steps.single.state = RunState.done;
      first.touch();
      second.steps.single.state = RunState.done;
      second.touch();
      final alone = runs.begin('quick', ['what time is it'], expected: const Duration(seconds: 1));
      clock.elapse(const Duration(seconds: 2));
      alone.steps.single.state = RunState.done;
      alone.touch();
      clock.elapse(const Duration(seconds: 40));
      expect(alone.shown, isFalse, reason: 'a quick job after the others finished gets no card');
    });
  });

  test('explicit queue queries work empty and reveal all active job rows', () {
    fakeAsync((clock) {
      final runs = HaleyRuns.instance;
      expect(runs.voice('What is in the queue?'), 'There is nothing in the queue.');
      expect(runs.voice('show my list'), isNull);
      final first = runs.begin('a picture', ['draw a red boat'], expected: const Duration(seconds: 2));
      first.steps.single.state = RunState.running;
      expect(first.shown, isFalse);
      expect(runs.voice("What's currently in my queue?"), contains('draw a red boat'));
      expect(first.shown, isTrue);
      final second = runs.begin('a sound', ['make a soft chime'], expected: const Duration(seconds: 2));
      expect(runs.voice('Please show the queue'), contains('2 jobs in the queue'));
      first.steps.single.state = RunState.done;
      second.steps.single.state = RunState.done;
      first.touch();
      second.touch();
      clock.elapse(const Duration(seconds: 31));
    });
  });

  test('estimates come from what the same kind of work took before', () {
    final runs = HaleyRuns.instance;
    expect(runs.expected(['make a picture of a cow']) > HaleyRuns.quick, isTrue);
    expect(runs.expected(['turn on the torch', 'set a timer for 5 minutes']) < HaleyRuns.quick, isTrue);
    runs.learned('turn on the torch', const Duration(seconds: 30));
    expect(runs.expected(['turn off the torch']) > HaleyRuns.quick, isTrue);
  });

  test('cancelling one waiting step leaves the others; cancel the rest stops what has not started', () {
    final runs = HaleyRuns.instance;
    final run = runs.begin('three', ['a one', 'b two', 'c three'], expected: const Duration(minutes: 5));
    run.steps[0].state = RunState.running;
    expect(runs.voice('cancel step two'), contains('Cancelled step 2'));
    expect(run.steps[1].state, RunState.cancelled);
    expect(run.steps[2].state, RunState.queued);
    expect(run.skip(1), isFalse, reason: 'a step that already started is not claimed as cancelled');
    var stopped = false;
    runs.stopActive = () => stopped = true;
    expect(runs.voice('cancel the rest'), contains('Cancelled what was left'));
    expect(stopped, isTrue);
    expect(run.steps[2].state, RunState.cancelled);
    expect(run.cancelled, isTrue);
  });

  test('a step that needs the owner takes a tap or the spoken equivalent, once', () async {
    final runs = HaleyRuns.instance;
    final run = runs.begin('send it', ['text sam'], expected: const Duration(minutes: 1));
    final answer = runs.ask(run, run.steps.first, 'I found Sam Lee, Sam Park. Which one should I text?', const ['Sam Lee', 'Sam Park']);
    expect(run.waiting, isNotNull);
    expect(runs.answer('the second one'), isTrue);
    expect(await answer, 'Sam Park');
    expect(runs.answer('the first one'), isFalse, reason: 'a second answer is not taken');

    final none = runs.ask(run, run.steps.first, 'Which one?', const ['Sam Lee', 'Sam Park', 'Neither']);
    expect(run.steps.first.labelFor('Neither'), 'Neither / choose another');
    expect(runs.answer('neither'), isTrue);
    expect(await none, isNull);
    expect(run.steps.first.state, RunState.cancelled);
    expect(run.steps.first.note, contains('neither'));

    final again = runs.ask(run, run.steps.first, 'Do you confirm execution?', const ['Yes', 'No']);
    expect(runs.answer('approve it'), isTrue);
    expect(await again, 'yes');
  });

  test('replies are read honestly', () {
    expect(stepOutcome('Timer set for 5 minutes.'), RunState.done);
    expect(stepOutcome('The Clock app did not take the timer.'), RunState.failed);
    expect(stepOutcome('Making your picture now. I will tell you when it is ready.'), RunState.uncertain);
    expect(stepQuestion('This action involves high-risk operations: x. Do you confirm execution?'), ['Yes', 'No']);
    expect(stepQuestion('I found Sam Lee, Sam Park. Which one should I text?'), ['Sam Lee', 'Sam Park', 'Neither']);
    expect(stepQuestion('Flashlight on.'), isNull);
  });

  test('a run interrupted by a restart is never replayed and never called done', () {
    final run = HaleyRun(1, 'x', ['a', 'b', 'c'])..shown = true;
    run.steps[0].state = RunState.done;
    run.steps[1].state = RunState.running;
    final back = HaleyRun.fromJson(run.toJson());
    expect(back.steps.map((s) => s.state), [RunState.done, RunState.uncertain, RunState.cancelled]);
    expect(back.over, isTrue);
  });

  testWidgets('the card shows the count, a Cancel on each waiting row and answer buttons', (tester) async {
    final runs = HaleyRuns.instance;
    final run = runs.begin('two things', ['make a picture of a cow', 'make the sound of rain'], expected: const Duration(minutes: 3));
    run.steps[0].state = RunState.running;
    run.touch();
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyRunCard(accent: Colors.cyan))));
    expect(find.textContaining('View queue · 0 of 2 done'), findsOneWidget);
    await tester.tap(find.textContaining('View queue'));
    await tester.pump();
    expect(find.byKey(const ValueKey('haley-run-skip-2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('haley-run-skip-1')), matching: find.text('Stop')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('haley-run-skip-2')), matching: find.text('Cancel')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('haley-run-skip-2')));
    await tester.pump();
    expect(run.steps[1].state, RunState.cancelled);

    String? tapped;
    runs.say = (w) => tapped = w;
    unawaited(runs.ask(run, run.steps[0], 'Do you confirm execution?', const ['Yes', 'No']));
    await tester.pump();
    expect(find.text('Decline'), findsOneWidget);
    await tester.tap(find.text('Approve'));
    expect(tapped, 'Yes');
    run.cancelRest();
    await tester.pump(const Duration(seconds: 6));
  });

  test('a finished queue is dismissed by its X or by words, a running one is not', () async {
    final runs = HaleyRuns.instance;
    final run = runs.begin('one and two', ['one', 'two'], expected: const Duration(seconds: 30));
    expect(runs.queue, [run]);
    expect(runs.voice('dismiss the queue'), startsWith('It is still running'));
    for (final s in run.steps) {
      s.state = RunState.done;
    }
    run.touch();
    expect(runs.queue, [run]);
    expect(runs.voice('close that queue box'), 'Okay.');
    expect(runs.queue, isEmpty);
    expect(runs.runs.contains(run), isTrue);
  });

  testWidgets('a finished queue card swipes away to the left', (tester) async {
    final runs = HaleyRuns.instance;
    final run = runs.begin('one and two', ['one', 'two'], expected: const Duration(seconds: 30));
    for (final s in run.steps) {
      s.state = RunState.done;
    }
    run.touch();
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyRunCard(accent: Colors.cyan))));
    expect(find.byKey(const ValueKey('haley-run-card')), findsOneWidget);
    await tester.drag(find.byKey(const ValueKey('haley-run-card')), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('haley-run-card')), findsNothing);
    expect(runs.queue, isEmpty);
  });
}

void unawaited(Future<void> f) {
}
