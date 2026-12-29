import 'package:flutter/services.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/haley_pc_link.dart';
import 'package:haley_core/link_merge.dart';
import 'package:haley_core/memory_ops.dart';
import 'package:haley_core/memory_log.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Pages implements PageStore {
  final files = <String, List<int>>{};
  @override
  Future<List<int>?> read(String n) async => files[n];
  @override
  Future<void> write(String n, List<int> b) async => files[n] = List.of(b);
  @override
  Future<void> delete(String n) async => files.remove(n);
  @override
  Future<List<String>> list() async => files.keys.toList();
  @override
  Future<T> exclusive<T>(Future<T> Function() body) => body();
}

class _SlowLog implements MemoryLog {
  _SlowLog(this.inner, this.during);
  final MemoryLog inner;
  final Future<Object?> Function() during;
  @override
  Future<void> append(List<Map<String, Object?>> rows) async {
    await inner.append(rows);
    await during();
  }
  @override
  Future<List<Map<String, Object?>>> readAll() => inner.readAll();
  @override
  Future<void> rewrite(Map<String, Map<String, Object?>> rows) => inner.rewrite(rows);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

void main() {
  _syncInQueue();
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'encrypted memory snapshot carries forget markers across restart and rejects relearning',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = FakeMemoryBackend();
      final store = await OwnerMemory.openBackend(backend);
      const update = (
        subject: 'drink',
        value: 'Tea',
        kind: MemoryKind.fact,
        source: 'pc',
      );
      const origin = MemorySource.ownerTyped;
      expect(
        await store.commitChanges(
          source: origin,
          upserts: [update],
          adopt: {'drink': (id: 'device1', updated: 15)},
        ),
        isNull,
      );
      expect(store.live.single.updatedMs, 15);
      expect(
        await store.commitChanges(source: origin, erase: ['drink']),
        isNull,
      );
      final again = await OwnerMemory.openBackend(backend);
      expect(again.forgottenIds, contains('device1'));
      expect(
        await again.commitChanges(source: origin, upserts: [update]),
        isNotNull,
      );
      expect(again.live, isEmpty);
    },
  );
  test('a received retirement is not an erase; an explicit forget is', () {
    final live = [
      MemoryEntry('d1', MemoryKind.fact, 'dog', 'Rex', 1, 1),
      MemoryEntry('c1', MemoryKind.fact, 'drink', 'Tea', 1, 1),
    ];
    final next = SyncReplica()
      ..put({'id': 'd1', 'type': 'memory', 'kind': 'fact', 'subject': 'dog', 'value': 'Rex', 'at': 1})
      ..put({'id': 'c1', 'type': 'memory', 'kind': 'fact', 'subject': 'drink', 'value': 'Tea', 'at': 1});
    next.retire('d1');
    next.forget('c1');
    final gone = HaleyPcLink.removals(live, next);
    expect(gone.retire, ['dog']);
    expect(gone.erase, ['drink']);
  });
  test('restoring an old memory backup keeps later forgets', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    expect(await store.commitChanges(source: origin, upserts: [
      (subject: 'dog', value: 'Rex', kind: MemoryKind.fact, source: 'pc'),
      (subject: 'drink', value: 'Tea', kind: MemoryKind.fact, source: 'pc'),
    ]), isNull);
    final backup = backend.payload!;
    expect(await store.commitChanges(source: origin, erase: ['dog']), isNull);
    final carried = await OwnerMemory.carryErasures(backup, backend.payload);
    final restored = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = carried..version = 1);
    expect(restored.live.map((e) => e.subject), ['drink']);
    expect(await restored.commitChanges(source: origin, upserts: [
      (subject: 'dog', value: 'Rex', kind: MemoryKind.fact, source: 'pc')]), isNotNull);
    expect(await OwnerMemory.carryErasures(backup, '{broken'), isNull);
    // A backup holding the value only in history (after a tidy) is scrubbed too, and
    // preparing it notifies no forget listener.
    var told = 0;
    void listen(String _) => told++;
    OwnerMemory.forgottenListeners.add(listen);
    final old = jsonEncode({...(jsonDecode(backup) as Map), 'entries': [],
      'layers': {'episodes': [{'at': 1, 'u': 'my dog Rex barked', 'h': 'Ha.'}, {'at': 2, 'u': 'lunch', 'h': 'ok'}]}});
    final clean = await OwnerMemory.carryErasures(old, backend.payload);
    OwnerMemory.forgottenListeners.remove(listen);
    expect(clean, isNot(contains('Rex')));
    expect(clean, contains('lunch'));
    expect(told, 0);
  });
  test('restore records exact live-to-backup changes, not backup replay work', () async {
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const source = MemorySource.ownerTyped;
    const older = [
      {'at': 11, 'u': 'first', 'h': 'one'},
      {'at': 12, 'u': 'second', 'h': 'two'},
      {'at': 12, 'u': 'second', 'h': 'two'},
    ];
    expect(await store.commitChanges(source: source, upserts: [
      (subject: 'drink', value: 'Tea', kind: MemoryKind.fact, source: 'pc'),
      (subject: 'pet', value: 'Rex', kind: MemoryKind.fact, source: 'pc'),
    ], layers: {'episodes': older}), isNull);
    final backup = jsonDecode(backend.payload!) as Map;
    final backupOnly = MemoryOp(kind: MemoryOpKind.legacy);
    (backup['outbox']['p'] as List).add(backupOnly.toJson());
    expect(await store.commitChanges(source: source, erase: ['pet'], upserts: [
      (subject: 'drink', value: 'Coffee', kind: MemoryKind.fact, source: 'pc'),
      (subject: 'city', value: 'Durham', kind: MemoryKind.fact, source: 'pc'),
    ], layers: {'episodes': older.reversed.toList()}), isNull);
    final pending = store.outbox.pending.map((o) => o.id).toList();
    final version = backend.version;
    final prepared = await OwnerMemory.carryErasures(jsonEncode(backup), backend.payload);
    final after = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = prepared..version = 1);
    expect(after.outbox.pending.map((o) => o.id), [...pending, after.outbox.pending.last.id]);
    expect(after.outbox.pending.any((o) => o.id == backupOnly.id), isFalse);
    expect(after.live.single.value, 'Tea');
    expect(after.layers['episodes'], older);
    final checkpoint = after.outbox.pending.last;
    expect(checkpoint.kind, MemoryOpKind.restore);
    expect(checkpoint.delta, containsAll([
      containsPair('t', 'fact'),
      allOf(containsPair('t', 'fact-'), containsPair('s', 'city')),
      allOf(containsPair('t', 'layer'), containsPair('k', 'episodes'), containsPair('v', older)),
    ]));
    expect(checkpoint.delta.where((d) => d['t'] == 'fact').single['e'], containsPair('value', 'Tea'));
    expect(prepared, isNot(contains('Rex')));

    // A forget that lands after preparation invalidates its CAS, so the stale
    // restore cannot reintroduce Tea.
    expect(await store.commitChanges(source: source, erase: ['drink']), isNull);
    expect((await backend.commit(version, prepared!)).status.name, 'conflict');
    expect(backend.payload, isNot(contains('Tea')));
  });

  test('an Android forget supplies marks that keep the value out of late synced rows', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    expect(await store.commitChanges(source: origin, upserts: [
      (subject: 'city', value: 'Blue Lagoon', kind: MemoryKind.fact, source: 'pc')]), isNull);
    expect(await store.commitChanges(source: origin, erase: ['city']), isNull);
    final again = await OwnerMemory.openBackend(backend);
    expect(again.erasedMarks, isNotEmpty);
    expect(backend.payload!.toLowerCase(), isNot(contains('lagoon')));
    final local = SyncReplica()..merge({'v': 1, 'records': [], 'dead': [], 'forgotten': [], 'erased': again.erasedMarks.toList()});
    local.merge({'v': 1, 'records': [journalRow('episodes', {'at': 2, 'u': 'the blue lagoon trip', 'h': 'Fun.'})], 'dead': [], 'forgotten': []});
    expect(local.records, isEmpty);
  });
  test('S1: every commit carries an op in the same snapshot; a replayed op changes nothing', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    final op = MemoryOp(kind: MemoryOpKind.undo, subjects: ['dog']);
    const dog = (subject: 'dog', value: 'Rex', kind: MemoryKind.fact, source: 'pc');
    expect(await store.commitChanges(source: origin, upserts: [dog], op: op), isNull);
    final v = backend.version;
    final again = await OwnerMemory.openBackend(backend);
    expect(again.outbox.isApplied(op.id), isTrue);
    expect(again.outbox.pending.single.kind, MemoryOpKind.undo);
    // Replaying after a crash: no second commit, and a stale expectedVersion is not an error.
    expect(await again.commitChanges(source: origin, expectedVersion: v - 1,
        upserts: [(subject: 'dog', value: 'Max', kind: MemoryKind.fact, source: 'pc')], op: op), isNull);
    expect(backend.version, v);
    expect(again.live.single.value, 'Rex');
    // Legacy callers get a generated op.
    expect(await again.commitChanges(source: origin, erase: ['dog']), isNull);
    expect((await OwnerMemory.openBackend(backend)).outbox.pending.last.kind, MemoryOpKind.legacy);
  });
  test('S1.3c: two edits to one fact before draining keep both revisions in their ops', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    for (final v in ['Rex', 'Max']) {
      expect(await store.commitChanges(source: origin, upserts: [(subject: 'dog', value: v, kind: MemoryKind.fact, source: 'pc')]), isNull);
    }
    List<Object?> facts() => [for (final op in store.outbox.pending) for (final d in op.delta) if (d['t'] == 'fact') (d['e'] as Map)['value']];
    expect(facts(), ['Rex', 'Max']);
    // Forget reaches the pending records too: no erased value waits for the log.
    expect(await store.commitChanges(source: origin, erase: ['dog']), isNull);
    expect(facts(), isEmpty);
    expect(store.outbox.pending.last.delta.any((d) => d['t'] == 'fact-' && d['s'] == 'dog'), isTrue);
    expect(backend.payload, isNot(contains('Rex')));
  });
  test('S1.3f: the shadow writer moves committed ops into the page log, once', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    for (final v in ['Rex', 'Max']) {
      expect(await store.commitChanges(source: origin, upserts: [(subject: 'dog', value: v, kind: MemoryKind.fact, source: 'pc')]), isNull);
    }
    final log = await MemoryLog.open(_Pages());
    expect(await store.drainTo(log), 2);
    expect(store.outbox.pending, isEmpty);
    expect(await store.drainTo(log), 0); // the drain commit records no op of its own
    final rows = await log.readAll();
    final values = [for (final r in rows) for (final d in (r['op'] as Map)['d'] as List) if (d['t'] == 'fact') d['e']['value']];
    expect(values, ['Rex', 'Max']);
    expect(store.live.single.value, 'Max'); // facts untouched
  });
  test('S1.3g: a forget after draining scrubs the value from every log page', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    final pages = _Pages();
    final log = await MemoryLog.open(pages);
    for (final v in ['Rex', 'Max']) {
      expect(await store.commitChanges(source: origin, upserts: [(subject: 'dog', value: v, kind: MemoryKind.fact, source: 'pc')]), isNull);
    }
    expect(await store.commitChanges(source: origin, upserts: [(subject: 'drink', value: 'Tea', kind: MemoryKind.fact, source: 'pc')]), isNull);
    await store.drainTo(log);
    expect(await store.commitChanges(source: origin, erase: ['dog']), isNull);
    await store.drainTo(log);
    final text = pages.files.values.map(String.fromCharCodes).join();
    expect(text, isNot(contains('Rex')));
    expect(text, isNot(contains('Max')));
    expect(text, contains('Tea'));
  });
  test('a Forget landing during a drain keeps the scrubbed version pending', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    expect(await store.commitChanges(source: origin, upserts: [(subject: 'dog', value: 'Rex', kind: MemoryKind.fact, source: 'pc')]), isNull);
    final other = await OwnerMemory.openBackend(backend);
    final pages = _Pages();
    final log = await MemoryLog.open(pages);
    final slow = _SlowLog(log, () => other.commitChanges(source: origin, erase: ['dog']));
    final id = store.outbox.pending.single.id;
    expect(await store.drainTo(slow), 0);
    // The scrubbed version of that exact op is still pending after the first drain.
    final after = await OwnerMemory.openBackend(backend);
    expect(after.outbox.pending.any((op) => op.id == id), isTrue);
    await store.drainTo(log); // scrubs the stale copy, logs the erase
    final text = pages.files.values.map(String.fromCharCodes).join();
    expect(text, isNot(contains('Rex')));
    expect((await OwnerMemory.openBackend(backend)).outbox.pending, isEmpty);
  });
  test('a remote forget with no live fact scrubs older pending history; evidence is durable', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const origin = MemorySource.ownerTyped;
    expect(await store.commitChanges(source: origin, layers: {'episodes': [{'at': 1, 'u': 'my city is blue lagoon', 'h': 'ok'}, {'at': 1, 'u': 'my city is blue lagoon', 'h': 'ok'}]}), isNull);
    expect(() => ((store.outbox.pending.last.delta.first['v'] as List).first as Map)['u'] = 'x', throwsUnsupportedError);
    expect(await store.commitChanges(source: origin, layers: {'episodes': [for (var i = 0; i < 4; i++) {'at': 1, 'u': 'my city is blue lagoon', 'h': 'ok'}]}), isNull);
    expect(store.outbox.pending.last.delta.where((d) => d['t'] == 'row').length, 2); // multiset
    final marks = erasureMarks('city', 'blue lagoon').toList();
    expect(await store.commitChanges(source: origin, wiped: marks.toSet(), forgotten: {fact('city', 'blue lagoon')},
        layers: {'episodes': []}), isNull);
    expect(jsonEncode(store.outbox.toJson()), isNot(contains('lagoon')));
    final ev = store.outbox.pending.last.delta;
    expect(ev.any((d) => d['t'] == 'wipe') && ev.any((d) => d['t'] == 'deny'), isTrue);
  });
  test('remote forget reaches drained rows and facts even after retirement', () async {
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const source = MemorySource.ownerTyped;
    final log = await MemoryLog.open(_Pages());
    expect(await store.commitChanges(source: source, upserts: [
      (subject: 'city', value: 'Blue Lagoon', kind: MemoryKind.fact, source: 'pc'),
      (subject: 'drink', value: 'Tea', kind: MemoryKind.fact, source: 'pc'),
    ], layers: {'episodes': [{'at': 1, 'u': 'trip to the blue lagoon', 'h': 'ok'}]}), isNull);
    expect(await store.commitChanges(source: source, forget: ['city']), isNull);
    await store.drainTo(log);
    expect(jsonEncode(await log.readAll()).toLowerCase(), contains('blue lagoon'));
    expect(store.live.map((e) => e.subject), ['drink']);

    // A synced erase can arrive after a previous tidy removed the live fact.
    expect(await store.commitChanges(source: source, forgotten: {fact('city', 'Blue Lagoon')},
        wiped: erasureMarks('city', 'Blue Lagoon'), layers: {...store.layers, 'episodes': []}), isNull);
    expect((await OwnerMemory.openBackend(backend)).past, isEmpty);
    expect(await store.drainTo(log), 1);
    final kept = jsonEncode(await log.readAll()).toLowerCase();
    expect(kept, isNot(contains('blue lagoon')));
    expect(kept, contains('tea'));
  });

  test('remote erase filters past and nested undo through reopen and restore', () async {
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const source = MemorySource.ownerTyped;
    final rows = [
      {'subject':'city', 'value':'Blue Lagoon'},
      {'subject':'drink', 'value':'Tea'},
    ];
    final episodes = [
      {'u':'my city is Blue Lagoon', 'h':'ok'},
      {'u':'my drink is Tea', 'h':'ok'},
    ];
    expect(await store.commitChanges(source:source, layers:{
      'past':rows, 'tidyUndo':[{'at':1, 'entries':rows, 'episodes':episodes}],
    }), isNull);
    final old = backend.payload!;
    expect(await store.commitChanges(source:source, forgotten:{fact('city','Blue Lagoon')},
        wiped:erasureMarks('city','Blue Lagoon')), isNull);
    final restored = await OwnerMemory.carryErasures(old, backend.payload);
    expect(restored, isNotNull);
    for (final payload in [backend.payload!, restored!]) {
      expect(payload.toLowerCase(), isNot(contains('blue lagoon')));
      final opened = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = payload..version = 1);
      expect(opened.past.single['value'], 'Tea');
      final undo = (opened.layers['tidyUndo'] as List).single;
      expect(undo['entries'].single['value'], 'Tea');
      expect(undo['episodes'].single['u'], contains('Tea'));
    }
  });

  test('sealed shadow era rotates for erase, history deletion and restore', () async {
    final backend = FakeMemoryBackend();
    final store = await OwnerMemory.openBackend(backend);
    const source = MemorySource.ownerTyped;
    expect(store.shadowEra, isNull);
    expect(await store.commitChanges(source: source, upserts: [
      (subject: 'city', value: 'Blue Lagoon', kind: MemoryKind.fact, source: 'pc'),
    ]), isNull);
    final first = store.shadowEra;
    expect(first, matches(RegExp(r'^[a-f0-9]{32}$')));
    final backup = backend.payload!;
    expect(await store.commitLayers((_) => {'episodes': [{'at': 1, 'u': 'garden', 'h': 'yes'}]},
        source), isNull);
    expect(store.shadowEra, first);
    final noChange = await OwnerMemory.openBackend(backend);
    expect(noChange.shadowEra, first);
    await store.drainTo(await MemoryLog.open(_Pages()));
    expect(store.shadowEra, first);

    expect(await store.commitLayers((_) => const {}, source, invalidateShadow: true), isNull);
    final afterHistory = store.shadowEra;
    expect(afterHistory, isNot(first));
    expect(await store.commitChanges(source: source, erase: ['city']), isNull);
    final afterErase = store.shadowEra;
    expect(afterErase, isNot(afterHistory));
    expect((await OwnerMemory.openBackend(backend)).shadowEra, afterErase);

    final carried = await OwnerMemory.carryErasures(backup, backend.payload);
    final restored = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = carried..version = 1);
    expect(restored.shadowEra, isNot(anyOf(first, afterHistory, afterErase, isNull)));
    expect(restored.live, isEmpty);

    final stale = jsonDecode(backend.payload!) as Map;
    stale['shadowEra'] = 'not-a-valid-shadow-era';
    final fromOld = await OwnerMemory.openBackend(
        FakeMemoryBackend()..payload = jsonEncode(stale)..version = 1);
    expect(fromOld.shadowEra, isNull);
    expect(await store.resetAfterCorruption(), 'Memory reset.');
    expect(store.shadowEra, isNull);
  });

  test('voice changes apply only to explicit sync requests', () {
    for (final request in [
      'turn on roaming for sync',
      'sync on any Wi-Fi',
      'block this network for sync',
      'pair with my PC',
      'unpair my PC',
    ]) {
      expect(HaleyPcLink.wants(request), isTrue, reason: request);
    }
    expect(HaleyPcLink.wants('turn on roaming'), isFalse);
  });
}

void _syncInQueue() {
  test('B37: a sync the owner asked for is in the queue card; the background sync is not', () async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const models = MethodChannel('haley/models');
    final calls = <String>[];
    m.setMockMethodCallHandler(models, (c) async {
      calls.add('${c.method} ${c.arguments is Map ? (c.arguments as Map)['title'] ?? '' : ''}'.trim());
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(models, null));
    Future<void> slow() => Future<void>.delayed(const Duration(milliseconds: 1200));
    await HaleyPcLink.inQueue('sync with my pc', true, slow);
    expect(calls.first, 'progressStart Syncing with your PC');
    expect(calls.last, 'progressClose');
    calls.clear();
    await HaleyPcLink.inQueue('auto', true, slow);
    await HaleyPcLink.inQueue('sync with my pc', false, slow);
    expect(calls, isEmpty);
  });
}
