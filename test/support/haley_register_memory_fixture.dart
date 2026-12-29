import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/memory_backend.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'haley_both_ways.dart';

Future<FakeMemoryBackend> fixtureLockerMemory() async {
  final store = FakeMemoryBackend();
  final writer = await OwnerMemory.openBackend(store);
  final staged = await writer.handle(
    'remember my locker is the blue sample box',
    MemorySource.ownerTyped,
  );
  expect(staged, isNotNull);
  expect(
    await writer.answer(
      'yes',
      source: MemorySource.ownerTyped,
      dedicatedTurn: true,
      challenge: writer.pendingChallenge,
    ),
    'Saved.',
  );
  return store;
}

void installLockerMemory(HaleyBothWays h, FakeMemoryBackend store) {
  HaleyMemory.instance.useForTest(() => OwnerMemory.openBackend(store));
  h.answers['haley/owner_memory.load'] = (_) => {
    'status': 'OK',
    'version': store.version,
    'payload': store.payload,
  };
  h.answers['haley/owner_memory.commit'] = (_) =>
      throw StateError('Recall must not write memory.');
}
