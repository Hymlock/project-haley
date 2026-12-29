/// Memory v2 S1: the operation envelope and outbox.
///
/// Every durable memory change carries one [MemoryOp]. The op travels inside the
/// same sealed snapshot as the change it describes, so the store, the outbox and the
/// applied receipt always commit together. A replay of an applied op is recognised
/// by its receipt and does nothing to memory; recovery then resumes only the steps
/// outside the store (settings, finalization).
library;

import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';

enum MemoryOpKind {
  remember, correct, erase, clear, retire, fold, episode, layers,
  restore, undo, merge, reset, legacy,
}

final _hex32 = RegExp(r'^[0-9a-f]{32}$');
final _rng = Random.secure();
String newOpId() => [for (var i = 0; i < 16; i++) _rng.nextInt(256).toRadixString(16).padLeft(2, '0')].join();

/// An exact stretch of the owner's words in one turn, the source of a change.
class SourceSpan {
  SourceSpan(this.turnId, this.start, this.end) {
    if (!_hex32.hasMatch(turnId) || start < 0 || end < start) throw const FormatException('span');
  }
  final String turnId;
  final int start, end;
  Map<String, Object> toJson() => {'turn': turnId, 's': start, 'e': end};
  static SourceSpan fromJson(Map j) => SourceSpan(j['turn'] as String, j['s'] as int, j['e'] as int);
}

class MemoryOp {
  MemoryOp({required this.kind, String? id, this.turnId, this.rootTurnId, int? at,
      List<SourceSpan> spans = const [], List<String> subjects = const [],
      List<Map<String, Object?>> delta = const []})
      : id = id ?? newOpId(),
        at = at ?? DateTime.now().millisecondsSinceEpoch,
        spans = List.unmodifiable(spans),
        subjects = List.unmodifiable(subjects),
        delta = List.unmodifiable([for (final d in delta) _frozen(jsonDecode(jsonEncode(d))) as Map<String, Object?>]) {
    validate();
  }
  final String id;
  final MemoryOpKind kind;
  final String? turnId, rootTurnId;
  final int at;
  final List<SourceSpan> spans;
  /// Normalized subjects touched; no values (the values live in the sealed store).
  final List<String> subjects;
  /// Exactly what this op's commit changed (facts set or removed, layer rows added
  /// or removed). The log is filled from these, never rebuilt from a later snapshot.
  final List<Map<String, Object?>> delta;
  /// A deep, unmodifiable copy: nested payloads can not change after commit.
  static Object? _frozen(Object? v) => switch (v) {
        Map m => Map<String, Object?>.unmodifiable({for (final e in m.entries) e.key as String: _frozen(e.value)}),
        List l => List<Object?>.unmodifiable([for (final x in l) _frozen(x)]),
        _ => v,
      };

  MemoryOp withDelta(List<Map<String, Object?>> d) => MemoryOp(kind: kind, id: id, turnId: turnId,
      rootTurnId: rootTurnId, at: at, spans: spans, subjects: subjects, delta: d);

  /// Ops that finish outside the memory store (sync merge, undo, restore): their
  /// receipt is pinned until the caller acknowledges its own finalization.
  bool get crossStore => const {MemoryOpKind.merge, MemoryOpKind.undo, MemoryOpKind.restore}.contains(kind);
  /// The operation's identity for replay checks; its delta is filled in at commit.
  String get canonical => jsonEncode(toJson()..remove('d'));

  void validate() {
    if (!_hex32.hasMatch(id)) throw const FormatException('op id');
    for (final t in [turnId, rootTurnId]) {
      if (t != null && !_hex32.hasMatch(t)) throw const FormatException('turn id');
    }
    if (delta.any((d) => d['t'] is! String)) throw const FormatException('op delta');
    if (at < 0 || spans.length > 64 || subjects.length > 256 || subjects.any((s) => s.length > 256)) {
      throw const FormatException('op size');
    }
  }

  Map<String, Object?> toJson() => {
        'id': id, 'k': kind.name, 'at': at,
        if (turnId != null) 't': turnId,
        if (rootTurnId != null) 'r': rootTurnId,
        if (spans.isNotEmpty) 'sp': [for (final s in spans) s.toJson()],
        if (subjects.isNotEmpty) 'su': subjects,
        if (delta.isNotEmpty) 'd': delta,
      };

  static MemoryOp fromJson(Map j) => MemoryOp(
        id: j['id'] as String,
        kind: MemoryOpKind.values.byName(j['k'] as String),
        at: j['at'] as int,
        turnId: j['t'] as String?,
        rootTurnId: j['r'] as String?,
        spans: [for (final s in (j['sp'] as List? ?? const [])) SourceSpan.fromJson(s as Map)],
        subjects: List<String>.from(j['su'] as List? ?? const []),
        delta: [for (final d in (j['d'] as List? ?? const [])) Map<String, Object?>.from(d as Map)],
      );
}

/// Pending ops not yet copied to the log, plus receipts of applied ops.
/// Lives inside the sealed snapshot. Pending ops are never dropped: only the log
/// writer removes them, after its own durable write ([drained]).
class MemoryOutbox {
  MemoryOutbox();
  static const maxReceipts = 1024;
  final pending = <MemoryOp>[];
  final applied = <String>[];
  /// Receipts kept regardless of age until [acknowledge] (cross-store ops).
  final pinned = <String>{};
  /// A short digest of each receipt's canonical op, so a reused id is caught even
  /// after its op has drained out of [pending].
  final digests = <String, String>{};
  static String _dig(MemoryOp op) => sha256.convert(utf8.encode(op.canonical)).toString().substring(0, 16);

  bool isApplied(String id) => applied.contains(id) || pinned.contains(id);

  /// True when [op] was already applied. A reused id must be the same operation.
  bool replays(MemoryOp op) {
    if (!isApplied(op.id)) return false;
    final known = digests[op.id];
    if (known != null && known != _dig(op)) throw const FormatException('op id reused for a different operation');
    return true;
  }

  /// The caller finished the steps outside the store; the receipt may now age out.
  void acknowledge(Iterable<String> ids) => pinned.removeAll(ids);

  /// Records [op] as applied in this commit. False (and no change) when it already was.
  bool add(MemoryOp op) {
    if (replays(op)) return false;
    pending.add(op);
    applied.add(op.id);
    digests[op.id] = _dig(op);
    if (op.crossStore) pinned.add(op.id);
    if (applied.length > maxReceipts) {
      // A receipt is only forgotten once drained from pending and not pinned.
      final keep = {for (final p in pending) p.id, ...pinned};
      for (var i = 0; i < applied.length && applied.length > maxReceipts;) {
        if (keep.contains(applied[i])) {
          i++;
        } else {
          digests.remove(applied.removeAt(i));
        }
      }
    }
    return true;
  }

  /// The log has durably written these ops; drop them from pending (receipts stay).
  /// Drops drained ops. With [versions] (id -> [deltaDigest]) an op is dropped only
  /// if its delta is still the one that was logged; a newer, scrubbed version stays.
  void drained(Iterable<String> ids, [Map<String, String>? versions]) {
    final done = ids.toSet();
    pending.removeWhere((op) => done.contains(op.id) && (versions == null || versions[op.id] == deltaDigest(op)));
  }

  static String deltaDigest(MemoryOp op) => sha256.convert(utf8.encode(jsonEncode(op.delta))).toString().substring(0, 16);

  Map<String, Object?> toJson() => {
        'p': [for (final op in pending) op.toJson()],
        'a': applied,
        if (pinned.isNotEmpty) 'pin': pinned.toList(),
        'dg': digests,
      };

  static MemoryOutbox fromJson(Object? j) {
    final box = MemoryOutbox();
    if (j == null) return box;
    if (j is! Map) throw const FormatException('outbox');
    for (final op in (j['p'] as List? ?? const [])) {
      box.pending.add(MemoryOp.fromJson(op as Map));
    }
    box.applied.addAll(List<String>.from(j['a'] as List? ?? const []));
    box.pinned.addAll(List<String>.from(j['pin'] as List? ?? const []));
    box.digests.addAll(Map<String, String>.from(j['dg'] as Map? ?? const {}));
    for (final op in box.pending) {
      box.digests.putIfAbsent(op.id, () => _dig(op));
    }
    final ids = [...box.applied, ...box.pinned];
    if (ids.any((id) => !_hex32.hasMatch(id))) throw const FormatException('receipt');
    if (box.applied.toSet().length != box.applied.length ||
        box.pending.map((p) => p.id).toSet().length != box.pending.length ||
        box.pending.any((p) => !box.applied.contains(p.id))) {
      throw const FormatException('outbox ids');
    }
    return box;
  }
}
