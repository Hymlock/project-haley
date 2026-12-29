import 'package:crypto/crypto.dart';
import 'package:haley_core/memory_ops.dart';
import 'package:haley_core/memory_shadow_plan.dart';
import 'package:test/test.dart';

void main() {
  final store = '0' * 32, epoch = '1' * 32, other = '2' * 32;
  final first = MemoryOp(
    kind: MemoryOpKind.remember,
    delta: [
      {'t': 'fact', 'value': 'fictitious 🌱'},
    ],
  );
  final second = MemoryOp(
    kind: MemoryOpKind.episode,
    delta: [
      {'t': 'row', 'v': 'test'},
    ],
  );
  final pending = [first, second];
  final plan = MemoryShadowPlan.prepare(
    storeId: store,
    epoch: epoch,
    sourceVersion: 17,
    pending: pending,
  )!;
  final receipt = (
    storeId: store,
    epoch: epoch,
    operations: [
      for (final row in plan.forStage)
        (id: row.id, sha256: sha256.convert(row.bytes).toString()),
    ],
  );
  List<String>? match({
    ShadowReceipt? staged,
    String? era,
    String? identity,
    int version = 17,
    List<MemoryOp>? now,
  }) => plan.match(
    currentStoreId: identity ?? store,
    currentEpoch: era ?? epoch,
    currentVersion: version,
    currentPending: now ?? pending,
    receipt: staged ?? receipt,
  );

  test(
    'only the exact receipt for the current sealed prefix can be considered',
    () {
      expect(match(), [first.id, second.id]);
      expect(match(version: 18), isNull); // another CAS won
      expect(match(era: other), isNull); // forget, restore, or reset
      expect(match(identity: other), isNull);
      expect(
        match(
          staged: (
            storeId: store,
            epoch: other,
            operations: receipt.operations,
          ),
        ),
        isNull,
      );
      expect(
        match(
          staged: (
            storeId: store,
            epoch: epoch,
            operations: receipt.operations.reversed.toList(),
          ),
        ),
        isNull,
      );
      expect(
        match(
          staged: (
            storeId: store,
            epoch: epoch,
            operations: [receipt.operations.first],
          ),
        ),
        isNull,
      );
      expect(match(now: [first.withDelta([]), second]), isNull);
      expect(match(now: [second]), isNull);
    },
  );

  test(
    'the bridge cannot mutate the captured bytes and an absent era never stages',
    () {
      final bytes = plan.forStage.first.bytes;
      bytes.fillRange(0, bytes.length, 0);
      expect(match(), [first.id, second.id]);
      expect(
        MemoryShadowPlan.prepare(
          storeId: store,
          epoch: null,
          sourceVersion: 17,
          pending: pending,
        ),
        isNull,
      );
    },
  );

  test('a missing post-reopen receipt leaves the sealed replay source', () {
    final authoritative = MemoryOutbox()..add(first);
    final firstPlan = MemoryShadowPlan.prepare(
      storeId: store, epoch: epoch, sourceVersion: 17, pending: authoritative.pending,
    )!;
    final missing = firstPlan.match(
      currentStoreId: store, currentEpoch: epoch, currentVersion: 17,
      currentPending: authoritative.pending, receipt: null,
    );
    expect(missing, isNull);
    final reopened = MemoryOutbox.fromJson(authoritative.toJson());
    final replay = MemoryShadowPlan.prepare(
      storeId: store, epoch: epoch, sourceVersion: 17, pending: reopened.pending,
    )!;
    expect(replay.forStage.single.bytes, firstPlan.forStage.single.bytes);
    // After a later Forget, the older stage receipt cannot be applied anyway.
    expect(replay.match(
      currentStoreId: store, currentEpoch: other, currentVersion: 17,
      currentPending: reopened.pending,
      receipt: (storeId: store, epoch: epoch, operations: [receipt.operations.first]),
    ), isNull);
  });

  test('prefix boundary never skips a too-large operation', () {
    final oversized = MemoryOp(
      kind: MemoryOpKind.episode,
      delta: [
        {'t': 'row', 'v': 'x' * (MemoryShadowPlan.maxEnvelopeBytes + 1)},
      ],
    );
    expect(
      () => MemoryShadowPlan.prepare(
        storeId: store,
        epoch: epoch,
        sourceVersion: 17,
        pending: [oversized, first],
      ),
      throwsFormatException,
    );
    final prefix = MemoryShadowPlan.prepare(
      storeId: store,
      epoch: epoch,
      sourceVersion: 17,
      pending: [first, oversized, second],
    )!;
    expect(prefix.forStage.map((p) => p.id), [first.id]);
  });
}
