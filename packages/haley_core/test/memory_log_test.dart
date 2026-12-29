import 'dart:convert';
import 'package:test/test.dart';
import 'package:haley_core/memory_log.dart';

class MemStore implements PageStore {
  final files = <String, List<int>>{};
  int? failAfter; // throw on this many successful writes (a crash)
  int writes = 0;
  @override
  Future<List<int>?> read(String name) async => files[name];
  @override
  Future<void> write(String name, List<int> bytes) async {
    if (failAfter != null && writes >= failAfter!) throw StateError('crash');
    writes++;
    files[name] = List.of(bytes);
  }
  @override
  Future<void> delete(String name) async => files.remove(name);
  @override
  Future<List<String>> list() async => files.keys.toList();
  Future<void> _tail = Future.value();
  @override
  Future<T> exclusive<T>(Future<T> Function() body) {
    final run = _tail.then((_) => body());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }
}

Map<String, Object> row(int i, [String text = 'turn']) => {'id': 'r$i', 'at': i, 'u': '$text $i'};

void main() {
  test('appends span pages, are idempotent and survive reopen', () async {
    final store = MemStore();
    final log = await MemoryLog.open(store);
    final big = List.filled(3000, 'é').join(); // multibyte
    await log.append([for (var i = 0; i < 60; i++) row(i, big)]);
    await log.append([row(5, big), row(60)]); // r5 repeats
    expect(log.pages.length, greaterThan(1));
    final again = await MemoryLog.open(store);
    final all = await again.readAll();
    expect(all.map((r) => r['id']).toSet().length, 61);
    expect(all.length, 61);
    expect((await again.readSpan(10, 20)).length, 10);
  });

  test('a crash at every write leaves exactly the old or the new log', () async {
    for (var n = 0; n < 12; n++) {
      final store = MemStore();
      final log = await MemoryLog.open(store);
      await log.append([for (var i = 0; i < 5; i++) row(i)]);
      final before = (await log.readAll()).length;
      store
        ..writes = 0
        ..failAfter = n;
      try {
        await log.append([for (var i = 5; i < 40; i++) row(i, List.filled(2000, 'x').join())]);
      } on StateError {
        // crashed mid-append
      }
      store.failAfter = null;
      final reopened = await MemoryLog.open(store);
      final count = (await reopened.readAll()).length;
      expect(count == before || count == 40, isTrue, reason: 'crash after $n writes gave $count');
      // Leftover pages from the crash are cleaned on open.
      expect(store.files.length, reopened.pages.length + 1);
    }
  });

  test('two instances interleave safely; batch ids dedup; oversized rows refused', () async {
    final store = MemStore();
    final a = await MemoryLog.open(store);
    final b = await MemoryLog.open(store);
    await Future.wait([
      a.append([for (var i = 0; i < 30; i++) row(i, List.filled(3000, 'a').join())]),
      b.append([for (var i = 30; i < 60; i++) row(i, List.filled(3000, 'b').join())]),
      MemoryLog.open(store), // a third opener's sweep cannot delete in-flight pages
    ]);
    final all = await (await MemoryLog.open(store)).readAll();
    expect(all.length, 60);
    // A stale reader whose pages were replaced reloads and still reads everything.
    expect((await a.readAll()).length, 60);
    await a.append([row(70), row(70)]);
    expect(() => a.append([row(71, 'x'), row(71, 'y')]), throwsFormatException);
    expect(() => a.append([row(72, List.filled(600000, 'z').join())]), throwsFormatException);
    expect((await a.readAll()).where((r) => r['id'] == 'r70').length, 1);
  });

  test('erase removes the text from every page and blocks re-append', () async {
    final store = MemStore();
    final log = await MemoryLog.open(store);
    await log.append([row(1, 'secret lagoon'), row(2, 'lunch')]);
    await log.erase({'r1'});
    expect(store.files.values.map(String.fromCharCodes).join(), isNot(contains('lagoon')));
    final again = await MemoryLog.open(store);
    await again.append([row(1, 'secret lagoon')]); // a stale replay
    expect((await again.readAll()).map((r) => r['id']), ['r2']);
  });
  test('rewrite is all-or-nothing at a crash; inputs validated first', () async {
    for (var crashAt = 0; crashAt < 4; crashAt++) {
      final store = MemStore();
      final log = await MemoryLog.open(store);
      await log.append([row(1, 'secret'), row(2, 'keep')]);
      store.failAfter = store.writes + crashAt;
      try {
        await log.rewrite({'r1': {'id': 'r1', 'at': 1, 'u': 'clean'}});
      } on Object {/* crashed */}
      store.failAfter = null;
      final rows = await (await MemoryLog.open(store)).readAll();
      final t = jsonEncode(rows);
      expect(t.contains('secret') != t.contains('clean'), isTrue);
      expect(t, contains('keep'));
    }
    final log = await MemoryLog.open(MemStore());
    expect(() => log.rewrite({'r1': {'id': 'r9', 'at': 1}}), throwsFormatException);
  });
}
