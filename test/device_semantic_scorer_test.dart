import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/device_semantic_scorer.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/owner_memory.dart';

void main() {
  late OwnerMemory memory;
  final seen = <List<String>>[];
  setUp(() async {
    seen.clear();
    memory = await OwnerMemory.openBackend(FakeMemoryBackend());
    final gate = JarvisMemoryGate(memory);
    for (final fact in ['remember my car is a blue Civic', 'remember my dentist is Dr Ruiz']) {
      final r = await gate.intercept(fact, JarvisTurnOrigin.ownerTyped);
      gate.readBackShown(r!.readBackId!);
      await gate.intercept('yes', JarvisTurnOrigin.ownerTyped);
    }
  });

  DeviceSemanticScorer scorer(List<double> sem) => DeviceSemanticScorer((q, keys, texts) async {
        seen
          ..add(keys)
          ..add(texts);
        return sem;
      });

  test('a question in other words finds the right fact through the encoder', () async {
    final a = await memory.querySemantic('which vehicle do I drive', scorer([0.62, 0.05]));
    expect(a, isA<MemoryFound>());
    expect(a.spoken, contains('Civic'));
    expect(seen.first.every((k) => RegExp(r'^.+:\d+$').hasMatch(k)), isTrue, reason: 'cache keys carry the version');
  });

  test('a reused row identity cannot reuse the vector of different text', () async {
    final s = scorer([0.6]);
    const old = MemoryEntry('e:0', MemoryKind.fact, 'old topic', 'first reading', 1, 0);
    const next = MemoryEntry('e:0', MemoryKind.fact, 'new topic', 'different reading', 1, 0);
    await s.score('which topic', [old]);
    await s.score('which topic', [next]);
    await s.score('which topic', [next]);
    expect(seen[0].single, isNot(seen[2].single));
    expect(seen[2].single, seen[4].single);
    expect(seen[0].single, isNot(contains('old topic')));
  });

  test('weak or tied scores do not guess', () async {
    expect(await memory.querySemantic('what do I like to eat', scorer([0.1, 0.12])), isNot(isA<MemoryFound>()));
    expect(await memory.querySemantic('who do I see', scorer([0.5, 0.48])), isA<MemoryAmbiguous>());
  });

  test('a broken encoder answer falls back to plain word matching', () async {
    final a = await memory.querySemantic('what is my dentist', scorer([0.9]));
    expect(a, isA<MemoryFound>());
    expect(a.spoken, contains('Ruiz'));
  });

  test('spoken reads reach the encoder through the memory gate, and a forget is honoured at once', () async {
    final gate = JarvisMemoryGate(memory);
    memory.scorer = scorer([0.62, 0.05]);
    final r = await gate.intercept("what's my vehicle", JarvisTurnOrigin.ownerTyped);
    expect(r?.text, contains('Civic'));
    final f = await gate.intercept('forget my car', JarvisTurnOrigin.ownerTyped);
    gate.readBackShown(f!.readBackId!);
    await gate.intercept('yes', JarvisTurnOrigin.ownerTyped);
    memory.scorer = scorer([0.62]); // only the dentist is live now
    final again = await gate.intercept("what's my vehicle", JarvisTurnOrigin.ownerTyped);
    expect(again?.text, isNot(contains('Civic')));
  });
}
