import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const text = 'brain dump: remember that my QA cedar folder is marsh silk; what time is it';
  const value = 'marsh silk';

  test('typed compound request never stores an unconfirmed memory write in queue labels', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyRuns.instance.resetForTest();
    var commits = 0;
    for (final method in ['commit', 'commitChecked', 'reset']) {
      h.answers['haley/owner_memory.$method'] = (_) {
        commits++;
        return {'status': 'WRITE_FAILED', 'version': 0};
      };
    }
    final stamp = List.filled(64, 'b').join();
    h.answers['haley/owner_memory.load'] = (_) => {'status': 'EMPTY', 'version': 0};
    h.answers['haley/owner_memory.loadChecked'] =
        (_) => {'status': 'EMPTY', 'version': 0, 'stamp': stamp};
    final service = JarvisService.instance;
    final statuses = <String>[];
    void onStatus() => statuses.add(service.statusMessage);
    service.addListener(onStatus);
    addTearDown(() {
      service.removeListener(onStatus);
      service.expireTypedMemoryReadBack(reason: 'fixture ended');
    });
    await h.screen(text);
    final run = HaleyRuns.instance.runs.firstWhere((run) => run.steps.length == 2);
    expect(statuses, everyElement(isNot(contains(value))));
    expect(run.toJson().toString(), isNot(contains(value)));
    expect(h.spoken, isNot(contains(value)));
    expect(run.steps.map((step) => step.state), [RunState.failed, RunState.done]);
    expect(run.steps.first.note, contains('Ask for this step on its own.'));
    expect(commits, 0);
    expect(service.typedMemoryReadBack, isNull);
  });

  test('wake compound memory text never leaves through queue history or announcements', () async {
    SharedPreferences.setMockInitialValues({});
    HaleyRuns.instance.resetForTest();
    final events = <Map<String, Object?>>[];
    final turn = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      documentReply: (_) async => null,
      documentGoal: (_) async => null,
      announce: events.add,
    );
    final result = await turn.dispatchFromHome(text);
    expect(result['handled'], isTrue);
    final run = HaleyRuns.instance.runs.firstWhere((run) => run.steps.length == 2);
    for (var i = 0; !run.over && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(run.over, isTrue);
    final prefs = await SharedPreferences.getInstance();
    String? saved;
    for (var i = 0; i < 100; i++) {
      await prefs.reload();
      saved = prefs.getString('haley_runs_v1');
      if (saved?.contains('3:12 PM') == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(saved, contains('3:12 PM'));
    expect(saved, isNot(contains(value)));
    expect(run.toJson().toString(), isNot(contains(value)));
    expect(events.toString(), isNot(contains(value)));
    expect(result.toString(), isNot(contains(value)));
    expect(run.steps.map((step) => step.state), [RunState.failed, RunState.done]);
    expect(run.steps.first.note, contains('Ask for this step on its own.'));
    expect(run.steps.last.note, 'It is 3:12 PM.');
  });
}

