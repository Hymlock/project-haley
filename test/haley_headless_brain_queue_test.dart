import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('private reads are left out of Home queue history and speech', () async {
    const bridge = MethodChannel('haley/companion');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var readCalls = 0;
    messenger.setMockMethodCallHandler(bridge, (_) async { readCalls++; return 'private-test-content'; });
    addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    final events = <Map<String, Object?>>[];
    final done = Completer<void>();
    final turn = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      documentReply: (_) async => null,
      documentGoal: (_) async => null,
      announce: (event) {
        events.add(event);
        if (event["kind"] == "run" && event["over"] == true && !done.isCompleted) done.complete();
      },
    );
    final result = await turn.dispatchFromHome('read my clipboard; what time is it');
    expect(result['handled'], isTrue);
    if (result['working'] == true) await done.future.timeout(const Duration(seconds: 4));
    expect(readCalls, 0);
    final row = HaleyRuns.instance.runs.single;
    expect(row.steps.first.note, contains('Ask for this step on its own.'));
    expect(row.steps.last.state, RunState.done);
    expect(row.toJson().toString(), isNot(contains('private-test-content')));
    expect(events.toString(), isNot(contains('private-test-content')));
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyRuns.instance.resetForTest();
  });

  test('cold Home brain dump continues after a failure and reports both results', () async {
    final gate = Completer<void>();
    final done = Completer<Map<String, Object?>>();
    final calls = <String>[];
    final turn = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      stepQuick: Duration.zero,
      documentReply: (_) async => null,
      documentGoal: (words) async {
        if (words == 'do the demo task') {
          calls.add(words);
          await gate.future;
          throw StateError('synthetic host failure');
        }
        return null;
      },
      announce: (event) {
        if (event['kind'] == 'run' && event['spoken'].toString().startsWith('Finished:') && !done.isCompleted) {
          done.complete(event);
        }
      },
    );
    final initial = await turn.dispatchFromHome('brain dump: do the demo task; what time is it');
    expect(initial['handled'], isTrue);
    expect(initial['working'], isTrue);
    expect(initial['spoken'], 'Working on 2 steps. They are on the queue card.');
    gate.complete();
    final end = await done.future.timeout(const Duration(seconds: 5));
    final row = HaleyRuns.instance.runs.single;
    expect(row.over, isTrue);
    expect(row.steps.map((s) => s.state), [RunState.failed, RunState.done]);
    expect(row.steps.first.note, contains('could not verify'));
    expect(row.steps.last.note, 'It is 3:12 PM.');
    expect(end['spoken'], startsWith('Finished: 1 of 2 done, 1 failed.'));
    expect(end['spoken'], endsWith('It is 3:12 PM.'));
    expect(calls, ['do the demo task']);
  });

  test('a queue never claims its native email-review window opened', () async {
    final done = Completer<void>();
    final turn = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      documentReply: (_) async => null,
      documentGoal: (_) async => null,
      announce: (event) {
        if (event['kind'] == 'run' && event['over'] == true && !done.isCompleted) done.complete();
      },
    );
    final result = await turn.dispatchFromHome('draft an email to jo@example.net saying hello; what time is it');
    expect(result['handled'], isTrue);
    if (result['working'] == true) await done.future.timeout(const Duration(seconds: 4));
    final row = HaleyRuns.instance.runs.single;
    expect(row.steps.first.state, RunState.failed);
    expect(row.steps.first.note, contains('Ask for this step on its own'));
    expect(row.toJson().toString(), isNot(contains('jo@example.net')));
    expect(row.steps.last.state, RunState.done);
  });
}
