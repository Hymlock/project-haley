/// Pure counterpart of the Android SQLite shadow transaction. This module
/// never writes, trims an outbox, or reads a database. A future caller must
/// use only a native receipt returned after commit and perform the sealed
/// compare-and-swap at [MemoryShadowPlan.sourceVersion].
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'memory_ops.dart';

typedef ShadowReceiptEntry = ({String id, String sha256});
typedef ShadowReceipt = ({
  String storeId,
  String epoch,
  List<ShadowReceiptEntry> operations,
});

final _opaque = RegExp(r'^[a-f0-9]{32}$');

final class MemoryShadowPlan {
  MemoryShadowPlan._(
    this.storeId,
    this.epoch,
    this.sourceVersion,
    this._planned,
  );

  static const maxBatch = 32;
  static const maxEnvelopeBytes = 1 << 20;
  static const maxBatchBytes = 4 << 20;
  final String storeId;
  final String epoch;
  final int sourceVersion;
  final List<({String id, Uint8List bytes, String sha256})> _planned;

  static Uint8List _bytes(MemoryOp op) =>
      Uint8List.fromList(utf8.encode(jsonEncode(op.toJson())));

  /// Snapshots one ordered prefix of the authoritative pending operations.
  /// An absent era means no staging. A too-large first operation is a visible
  /// error, not permission to skip it or pretend the rest can be published.
  static MemoryShadowPlan? prepare({
    required String storeId,
    required String? epoch,
    required int sourceVersion,
    required List<MemoryOp> pending,
  }) {
    if (epoch == null || pending.isEmpty) return null;
    if (!_opaque.hasMatch(storeId) ||
        !_opaque.hasMatch(epoch) ||
        sourceVersion <= 0) {
      throw const FormatException('invalid sealed shadow identity');
    }
    final seen = <String>{};
    final plans = <({String id, Uint8List bytes, String sha256})>[];
    var total = 0;
    for (final op in pending.take(maxBatch)) {
      final bytes = _bytes(op);
      if (bytes.length > maxEnvelopeBytes) {
        if (plans.isEmpty)
          throw const FormatException('shadow envelope too large');
        break;
      }
      if (total + bytes.length > maxBatchBytes) break;
      if (!seen.add(op.id)) throw const FormatException('duplicate shadow id');
      plans.add((
        id: op.id,
        bytes: bytes,
        sha256: sha256.convert(bytes).toString(),
      ));
      total += bytes.length;
    }
    return MemoryShadowPlan._(
      storeId,
      epoch,
      sourceVersion,
      List.unmodifiable(plans),
    );
  }

  /// Pass these exact UTF-8 bytes to Android; Java must not reserialize them.
  /// Each call gives the bridge a copy so it cannot change the plan.
  List<({String id, Uint8List bytes})> get forStage => [
    for (final p in _planned) (id: p.id, bytes: Uint8List.fromList(p.bytes)),
  ];

  /// Returns the acknowledged IDs only when the *whole* receipt still matches
  /// the current sealed revision. The caller still has to commit a CAS with
  /// that exact revision. A stale receipt is never sufficient to trim anything.
  List<String>? match({
    required String currentStoreId,
    required String? currentEpoch,
    required int currentVersion,
    required List<MemoryOp> currentPending,
    required ShadowReceipt? receipt,
  }) {
    if (receipt == null ||
        currentStoreId != storeId ||
        currentEpoch != epoch ||
        currentVersion != sourceVersion ||
        receipt.storeId != storeId ||
        receipt.epoch != epoch ||
        receipt.operations.length != _planned.length ||
        currentPending.length < _planned.length)
      return null;
    for (var i = 0; i < _planned.length; i++) {
      final p = _planned[i],
          op = currentPending[i],
          staged = receipt.operations[i];
      if (p.id != op.id ||
          p.id != staged.id ||
          p.sha256 != staged.sha256 ||
          p.sha256 != sha256.convert(_bytes(op)).toString())
        return null;
    }
    return List.unmodifiable(_planned.map((op) => op.id));
  }
}
