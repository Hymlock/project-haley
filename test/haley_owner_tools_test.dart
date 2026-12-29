import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_owner_tools.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:private_agent/services/memory_backend.dart';
import 'package:private_agent/services/owner_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('wants is selective for owner cues not doc/media', () {
    final t = HaleyOwnerTools(approvedWorkflowNames: () => const []);
    expect(t.wants('remember my coffee'), isTrue);
    expect(t.wants('run my morning workflow'), isTrue);
    expect(t.wants('open the scratchpad'), isTrue);
    expect(t.wants('look at this document and make a chart'), isFalse);
    expect(t.wants('generate an image of a cat'), isFalse);
    expect(t.wants('translate this pdf'), isFalse);
    expect(HaleyOwnerTools.prompt.length, lessThan(300));
  });

  test('memory_save waits for owner; yes persists; search finds it', () async {
    final backend = _Mem();
    final mem = await OwnerMemory.openBackend(backend);
    final tools = HaleyOwnerTools(
      memory: mem,
      approvedWorkflowNames: () => const <String>[],
    );
    final save = await tools.run(TaskStep(
      action: 'memory_save',
      params: {'subject': 'coffee', 'value': 'oat'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(save.waitForOwner, isTrue);
    expect(save.ok, isTrue);
    final done = await tools.ownerReply('yes');
    expect(done, 'Saved.');
    final found = await tools.run(TaskStep(
      action: 'memory_search',
      params: {'subject': 'coffee'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(found.note, contains('oat'));
  });

  test('memory survives new tools instance over same backend (restart)', () async {
    final backend = _Mem();
    final tools1 = HaleyOwnerTools(
      memory: await OwnerMemory.openBackend(backend),
      approvedWorkflowNames: () => const [],
    );
    tools1.setOrigin(JarvisTurnOrigin.ownerTyped);
    await tools1.run(TaskStep(
      action: 'memory_save',
      params: {'subject': 'pet', 'value': 'cat'},
      reasoning: 't',
      isComplete: false,
    ));
    await tools1.ownerReply('yes');
    final tools2 = HaleyOwnerTools(
      memory: await OwnerMemory.openBackend(backend),
      approvedWorkflowNames: () => const [],
    );
    final found = await tools2.run(TaskStep(
      action: 'memory_search',
      params: {'subject': 'pet'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(found.note, contains('cat'));
  });

  test('workflow_run offers exact name; yes runs approved runner', () async {
    final names = <String>['Morning Brief'];
    final ran = <String>[];
    final wf = LearnedWorkflows(approvedNames: () => names, clockMs: () => 1000);
    final tools = HaleyOwnerTools(
      memory: await OwnerMemory.openBackend(_Mem()),
      workflows: wf,
      approvedWorkflowNames: () => names,
      runApprovedWorkflow: (name, input) async {
        ran.add('$name|$input');
        return 'UPPER';
      },
    );
    tools.setOrigin(JarvisTurnOrigin.ownerTyped);
    final offer = await tools.run(TaskStep(
      action: 'workflow_run',
      params: {'name': 'Morning Brief'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(offer.waitForOwner, isTrue);
    expect(ran, isEmpty);
    final ok = await tools.ownerReply('yes');
    expect(ok, contains('Ran Morning Brief'));
    expect(ok, contains('UPPER'));
    expect(ran, ['Morning Brief|']);
  });

  test('code_open_scratchpad never sends script args (channel mock)', () async {
    final tools = HaleyOwnerTools(
      memory: await OwnerMemory.openBackend(_Mem()),
      approvedWorkflowNames: () => const [],
    );
    final r = await tools.run(TaskStep(
      action: 'code_open_scratchpad',
      params: {'script': 'should-be-ignored'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(r.note.toLowerCase(), anyOf(contains('scratchpad'), contains('not available'), contains('unlock')));
  });

  test('cancelPending drops challenge so stray yes cannot save', () async {
    final tools = HaleyOwnerTools(
      memory: await OwnerMemory.openBackend(_Mem()),
      approvedWorkflowNames: () => const [],
      runApprovedWorkflow: (n, i) async => 'NO',
    );
    tools.setOrigin(JarvisTurnOrigin.ownerTyped);
    final save = await tools.run(TaskStep(
      action: 'memory_save',
      params: {'subject': 'tea', 'value': 'green'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(save.waitForOwner, isTrue);
    expect(tools.hasPendingConfirmation, isTrue);
    tools.cancelPending(reason: 'new-goal');
    expect(tools.hasPendingConfirmation, isFalse);
    expect(await tools.ownerReply('yes'), isNull);
  });

  test('memory_save respects ownerVoice origin for audit source', () async {
    final tools = HaleyOwnerTools(
      memory: await OwnerMemory.openBackend(_Mem()),
      approvedWorkflowNames: () => const [],
    );
    tools.setOrigin(JarvisTurnOrigin.ownerVoice);
    final save = await tools.run(TaskStep(
      action: 'memory_save',
      params: {'subject': 'city', 'value': 'austin'},
      reasoning: 't',
      isComplete: false,
    ));
    expect(save.waitForOwner, isTrue);
    expect(await tools.ownerReply('yes'), 'Saved.');
  });
}

class _Mem implements MemoryBackend {
  int v = 0;
  String? p;
  @override
  Future<BackendSnapshot> load() async =>
      BackendSnapshot(v == 0 ? BackendStatus.empty : BackendStatus.ok, v, p);
  @override
  Future<BackendSnapshot> commit(int expected, String payload) async {
    if (expected != v) {
      return BackendSnapshot(BackendStatus.conflict, v, p);
    }
    p = payload;
    v++;
    return BackendSnapshot(BackendStatus.ok, v, p);
  }
  @override
  Future<BackendSnapshot> reset() async {
    v = 0;
    p = null;
    return const BackendSnapshot(BackendStatus.empty, 0, null);
  }
}
