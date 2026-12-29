import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_owner_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart' show JarvisTurnOrigin;
import 'package:private_agent/services/learned_workflows.dart';

void main() {
  const voice = JarvisTurnOrigin.ownerVoice;
  var now = 0;
  late List<String> names;
  late LearnedWorkflows wf;
  setUp(() {
    now = 0;
    names = ['Morning briefing', 'Clean up downloads', 'Night mode routine'];
    wf = LearnedWorkflows(approvedNames: () => names, clockMs: () => now);
  });

  test('a saved name is offered, and runs only after a fresh yes', () {
    expect(wf.intercept('run my morning briefing', voice)!.text, 'Run Morning briefing? Say yes.');
    final r = wf.intercept('yes', voice)!;
    expect(r.run, 'Morning briefing');
    expect(wf.intercept('yes', voice), isNull, reason: 'the offer is used up');
  });

  test('"do what you did last time" offers the last owner-run workflow', () {
    expect(wf.intercept('do what you did last time', voice)!.run, isNull);
    wf.ranByOwner('Clean up downloads');
    expect(wf.intercept('Do that again', voice)!.text, 'Run Clean up downloads? Say yes.');
    expect(wf.intercept('yes', voice)!.run, 'Clean up downloads');
  });

  test('a stale, foreign or other-route yes runs nothing', () {
    wf.intercept('run night mode', voice);
    now = 61000;
    expect(wf.intercept('yes', voice)!.run, isNull);
    wf.intercept('run night mode', voice);
    expect(wf.intercept('yes', JarvisTurnOrigin.ownerTyped)!.run, isNull);
    wf.intercept('run night mode', voice);
    expect(wf.intercept('yes', JarvisTurnOrigin.proactive)!.run, isNull);
  });

  test('unknown names and ordinary chat fall through; removed names do not run', () {
    expect(wf.intercept('run a marathon', voice), isNull);
    expect(wf.intercept('how was your day', voice), isNull);
    wf.intercept('run morning briefing', voice);
    names = ['Night mode routine'];
    expect(wf.intercept('yes', voice)!.run, isNull);
  });

  test('workflow tool refuses a non-owner offer and confirmation for an exact saved name', () async {
    final runs = <String>[];
    final tools = HaleyOwnerTools(
      workflows: wf,
      approvedWorkflowNames: () => names,
      runApprovedWorkflow: (name, _) async {
        runs.add(name);
        return 'mock complete';
      },
    );
    final step = TaskStep(
      action: 'workflow_run',
      params: {'name': 'Morning briefing'},
      reasoning: '',
      isComplete: false,
    );
    tools.setOrigin(JarvisTurnOrigin.external);
    final foreign = await tools.run(step);
    expect((foreign.ok, foreign.waitForOwner), (false, false));
    expect(tools.hasPendingConfirmation, isFalse);

    tools.setOrigin(voice);
    expect((await tools.run(step)).waitForOwner, isTrue);
    tools.setOrigin(JarvisTurnOrigin.external);
    await tools.ownerReply('yes');
    expect(runs, isEmpty);

    tools.setOrigin(voice);
    expect(await tools.ownerReply('yes'), isNull);
    expect((await tools.run(step)).waitForOwner, isTrue);
    expect(await tools.ownerReply('yes'), 'Ran Morning briefing. mock complete');
    expect(runs, ['Morning briefing']);
  });

  test('ranking: exact beats overlap, weak overlap is not offered', () {
    names = ['Morning news', 'Morning news and weather', 'Evening news'];
    expect(wf.suggest('morning news').first.name, 'Morning news');
    expect(wf.suggest('news'), isEmpty);
  });
}
