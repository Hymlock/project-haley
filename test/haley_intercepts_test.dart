import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart' show JarvisTurnOrigin;
import 'package:private_agent/services/learned_workflows.dart';

void main() {
  const voice = JarvisTurnOrigin.ownerVoice;
  late List<String> ran;
  late List<String> translated;
  late int now;
  late List<ModelKind?> loaded;
  HaleyIntercepts make() {
    final models = HaleyModelManager(memory: () async => const MemoryInfo(availableBytes: 8 << 30, lowMemory: false));
    return HaleyIntercepts(
      models: models,
      workflows: LearnedWorkflows(approvedNames: () => ['Morning briefing'], clockMs: () => now),
      pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (o, t, p) async => t),
      runWorkflow: (n) async {
        ran.add(n);
        return 'Done: $n';
      },
      extra: firstSliceAnswerers(
        translation: HaleyTranslation((text, from, to) async {
          loaded.add(models.running);
          translated.add('$text>$to');
          return {'ok': true, 'result': 'hola'};
        }),
      ),
    );
  }

  setUp(() {
    ran = [];
    translated = [];
    loaded = [];
    now = 0;
  });

  test('owner gate first: every non-owner origin, even a synthetic yes, reaches no handler', () async {
    final h = make();
    expect((await h.handle('run my morning briefing', voice))!.spoken, 'Run Morning briefing? Say yes.');
    for (final o in JarvisTurnOrigin.values.where((o) => o != voice && o != JarvisTurnOrigin.ownerTyped)) {
      expect(await h.handle('yes', o), isNull, reason: '$o');
      expect(await h.handle('translate hello to spanish', o), isNull, reason: '$o');
    }
    expect(ran, isEmpty);
    expect(translated, isEmpty);
    expect(await h.handle('yes', voice), isNull, reason: 'the non-owner turn cancelled the pending offer');
  });

  test('a pending offer runs only on the next same-route yes; intervening turns and age cancel it', () async {
    final h = make();
    await h.handle('run my morning briefing', voice);
    expect((await h.handle('yes', voice))!.spoken, 'Done: Morning briefing');
    await h.handle('run my morning briefing', voice);
    await h.handle('how was your day', voice);
    expect(await h.handle('yes', voice), isNull);
    await h.handle('run my morning briefing', voice);
    expect((await h.handle('yes', JarvisTurnOrigin.ownerTyped))!.spoken, contains('did not match'));
    await h.handle('run my morning briefing', voice);
    now = 61000;
    expect((await h.handle('yes', voice))!.spoken, contains('did not match'));
    expect(ran, ['Morning briefing']);
  });

  test('a direct handler that throws after dispatch does not claim nothing changed', () async {
    final h = HaleyIntercepts(
      models: HaleyModelManager(),
      workflows: LearnedWorkflows(approvedNames: () => const []),
      pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (_, _, _) async => ''),
      runWorkflow: (_) async => '',
      extra: [(wants: (words) => words == 'mock write',
        answerer: TurnAnswerer('mock', (_) async {
          ran.add('dispatched');
          throw StateError('synthetic private argument');
        }))],
    );
    final result = await h.handle('mock write', voice);
    expect(result?.spoken, contains('could not confirm'));
    expect(result?.display, isNull);
    expect(ran, ['dispatched']);
  });

  test('first-slice features: translation answers; chat falls through', () async {
    final h = make();
    expect((await h.handle('translate hello to spanish', voice))!.spoken, contains('hola'));
    expect(await h.handle('how was your day', voice), isNull);
    expect(await h.handle('read my texts', voice), isNull, reason: 'SMS is not in this slice');
  });
}
