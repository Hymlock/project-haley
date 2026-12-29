import 'dart:convert';
import 'package:test/test.dart';
import 'package:haley_core/memory_ops.dart';

void main() {
  final turn = 'a' * 32;
  test('an op round-trips, validates and carries spans without values', () {
    final op = MemoryOp(kind: MemoryOpKind.remember, turnId: turn, spans: [SourceSpan(turn, 3, 9)], subjects: ['dog name']);
    final back = MemoryOp.fromJson(jsonDecode(jsonEncode(op.toJson())));
    expect(back.toJson(), op.toJson());
    expect(() => MemoryOp(kind: MemoryOpKind.erase, turnId: 'not-hex'), throwsFormatException);
    expect(() => MemoryOp.fromJson({...op.toJson(), 'sp': [{'turn': turn, 's': 5, 'e': 2}]}), throwsFormatException);
  });
  test('a replayed op is recognised by its receipt and changes nothing', () {
    final box = MemoryOutbox();
    final op = MemoryOp(kind: MemoryOpKind.undo);
    expect(box.add(op), isTrue);
    final again = MemoryOutbox.fromJson(jsonDecode(jsonEncode(box.toJson())));
    expect(again.add(MemoryOp.fromJson(op.toJson())), isFalse);
    expect(again.pending, hasLength(1));
  });
  test('pending ops are never dropped; receipts trim only drained ops', () {
    final box = MemoryOutbox();
    final ops = [for (var i = 0; i < MemoryOutbox.maxReceipts + 50; i++) MemoryOp(kind: MemoryOpKind.episode)];
    ops.forEach(box.add);
    expect(box.pending, hasLength(ops.length));
    expect(box.applied, hasLength(ops.length)); // all still pending, so all receipts kept
    box.drained(ops.take(100).map((o) => o.id));
    box.add(MemoryOp(kind: MemoryOpKind.episode));
    expect(box.applied.length, MemoryOutbox.maxReceipts);
    expect(box.pending.every((p) => box.isApplied(p.id)), isTrue);
  });
  test('spans validate on construction, ids are consistent, receipts pin', () {
    expect(() => SourceSpan('x', 0, 1), throwsFormatException);
    final op = MemoryOp(kind: MemoryOpKind.remember, subjects: ['dog']);
    expect(() => (op.subjects as List).add('cat'), throwsUnsupportedError);
    final box = MemoryOutbox()..add(op);
    expect(() => box.add(MemoryOp(id: op.id, kind: MemoryOpKind.erase)), throwsFormatException);
    expect(() => MemoryOutbox.fromJson({'p': [op.toJson(), op.toJson()], 'a': [op.id]}), throwsFormatException);
    // A cross-store receipt outlives 1024+ later drained ops until acknowledged.
    final undo = MemoryOp(kind: MemoryOpKind.undo);
    box.add(undo);
    for (var i = 0; i < MemoryOutbox.maxReceipts + 10; i++) {
      final e = MemoryOp(kind: MemoryOpKind.episode);
      box.add(e);
      box.drained([e.id, op.id, undo.id]);
    }
    expect(box.isApplied(undo.id), isTrue);
    box.acknowledge([undo.id]);
    for (var i = 0; i < MemoryOutbox.maxReceipts + 10; i++) {
      final e = MemoryOp(kind: MemoryOpKind.episode);
      box..add(e)..drained([e.id]);
    }
    expect(box.isApplied(undo.id), isFalse);
  });
  test('a delayed retry of the stored envelope replays, pre- and post-drain; a different op with the id throws', () {
    final box = MemoryOutbox();
    final undo = MemoryOp(kind: MemoryOpKind.undo, at: 5);
    final stored = jsonDecode(jsonEncode(undo.toJson())); // what the link saved
    box.add(undo.withDelta([{'t': 'fact-', 's': 'dog', 'id': 'x'}]));
    final reopened = MemoryOutbox.fromJson(jsonDecode(jsonEncode(box.toJson())));
    expect(reopened.add(MemoryOp.fromJson(stored)), isFalse);
    expect(() => reopened.add(MemoryOp(id: undo.id, kind: MemoryOpKind.undo, at: 6)), throwsFormatException);
    reopened.drained([undo.id]);
    final later = MemoryOutbox.fromJson(jsonDecode(jsonEncode(reopened.toJson())));
    expect(later.add(MemoryOp.fromJson(stored)), isFalse);
    expect(() => later.add(MemoryOp(id: undo.id, kind: MemoryOpKind.merge, at: 5)), throwsFormatException);
  });
}
