import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/memory_backend.dart';
import 'package:private_agent/services/owner_memory.dart';

// Memory on the wake card (the memory-on-card design, Dec 9): one write only after the card
// spoke the whole read-back and the owner then said yes; nothing while locked.
void main() {
  late FakeMemoryBackend backend;
  late HaleyHeadlessTurn h;
  setUp(() async {
    backend = FakeMemoryBackend();
    final memory = await OwnerMemory.openBackend(backend);
    final gate = JarvisMemoryGate(memory, speaksLater: true);
    HaleyHeadlessTurn.memoryGateForTest = () async => gate;
    HaleyHeadlessTurn.resetMemoryForTest();
    HaleyHeadlessTurn.cardUnlocked = true;
    h = HaleyHeadlessTurn(deviceFacts: (m, [a]) async => null);
  });

  test('read-back, spoken in full, then yes: saved once', () async {
    final r = await h.run('remember that my favorite color is green, not blue');
    expect(r['spoken'], contains('green'));
    expect(r['privateRead'], isTrue);
    expect(backend.payload, isNull);
    HaleyHeadlessTurn.memorySpoken(r['memoryAck'] as String);
    expect((await h.run('yes'))['spoken'], 'Saved.');
    expect(backend.version, 1);
    // A second yes repeats nothing.
    final again = await h.run('yes');
    expect(backend.version, 1);
    expect(again['spoken'] ?? '', isNot('Saved.'));
  });

  test('a yes before the read-back finished, or after it was cut off, writes nothing', () async {
    final r = await h.run('remember that my locker code is on the fridge');
    expect(r['memoryAck'], isA<String>());
    expect((await h.run('yes'))['spoken'], JarvisMemoryGate.notFinished);
    expect(backend.payload, isNull);

    final r2 = await h.run('remember that my locker code is on the fridge');
    HaleyHeadlessTurn.memorySpoken(null); // cut off
    await h.run('yes');
    expect(backend.payload, isNull);
    expect(r2['memoryAck'], isA<String>());
  });

  test('locked: refused, nothing staged or said back', () async {
    HaleyHeadlessTurn.cardUnlocked = false;
    final r = await h.run('remember that my favorite color is green');
    expect(r['spoken'], startsWith('Unlock your phone'));
    expect(r['spoken'], isNot(contains('green')));
    expect(r['memoryAck'], isNull);
    expect(backend.payload, isNull);
  });

  test('the read-back is never kept for "say that again"', () async {
    HaleyHeadlessTurn.lastSpoken = 'earlier';
    final r = await h.run('remember that my favorite color is green');
    expect(r['spoken'], contains('green'));
    expect(HaleyHeadlessTurn.lastSpoken, isEmpty);
  });

  test('a queued step never stages or confirms a memory change', () async {
    final r = await runZoned(() => h.run('remember that my favorite color is green'),
        zoneValues: {HaleyDocumentTools.turnKey: 'step'});
    expect(r['memoryAck'], isNull);
    expect(r['spoken'], contains('on its own'));
    expect(backend.payload, isNull);
  });
}
