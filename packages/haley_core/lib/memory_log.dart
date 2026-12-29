/// Memory v2 S1.3: the add-only page log.
///
/// Records go into small pages; a manifest lists the live pages. A page is written
/// in full under a fresh name before the manifest that points at it, and the
/// manifest is the single switch, so a crash at any step leaves either the old
/// or the new log, never a mix. Files no manifest names are leftovers and are
/// cleaned on open. Sealing (encryption bound to store, name and schema) is the
/// platform adapter's job: [PageStore] only ever sees sealed bytes from it.
library;

import 'dart:convert';
import 'dart:math';
import 'link_wire.dart' show Json;

abstract class PageStore {
  Future<List<int>?> read(String name);
  /// Durable and atomic for one name (write to temp, fsync, rename).
  Future<void> write(String name, List<int> bytes);
  Future<void> delete(String name);
  Future<List<String>> list();
  /// Runs [body] as the only log writer across engines and processes (native:
  /// per-folder monitor plus a FileLock). Every write and the leftover sweep run inside.
  Future<T> exclusive<T>(Future<T> Function() body);
}

class LogPage {
  LogPage(this.name, this.count, this.bytes, this.first, this.last);
  final String name;
  final int count, bytes, first, last;
  Json toJson() => {'name': name, 'n': count, 'b': bytes, 'f': first, 'l': last};
  static LogPage fromJson(Map j) => LogPage(j['name'], j['n'], j['b'], j['f'], j['l']);
}

class MemoryLog {
  MemoryLog._(this._store);
  static const manifestName = 'manifest';
  /// Small pages keep memory use flat on a 3 GB phone.
  static const pageBytes = 64 * 1024;
  /// A bigger row is refused (it stays pending in the outbox), never dropped.
  static const maxRowBytes = 512 * 1024;
  final PageStore _store;
  final pages = <LogPage>[];
  int revision = 0;
  /// IDs in the newest page only (bounded). Appends come from the outbox, whose
  /// receipts already make each op unique; a re-append after a crash lands in the
  /// newest pages, and [readAll] keeps the first copy of any id.
  final _ids = <String>{};
  /// Erased record IDs: an erased record is never appended again (deletion markers).
  final gone = <String>{};
  final _rng = Random.secure();

  static Future<MemoryLog> open(PageStore store) async {
    final log = MemoryLog._(store);
    await store.exclusive(() async {
      await log._load();
      final live = {manifestName, for (final p in log.pages) p.name};
      for (final name in await store.list()) {
        if (!live.contains(name)) await store.delete(name);
      }
    });
    return log;
  }

  /// Reads the manifest (and the newest page's ids). Called at the start of every
  /// transaction, so a writer always builds on the latest published log.
  Future<void> _load() async {
    final raw = await _store.read(manifestName);
    pages.clear();
    gone.clear();
    _ids.clear();
    revision = 0;
    if (raw == null) return;
    final j = jsonDecode(utf8.decode(raw)) as Map;
    if (j['v'] != 1) throw const FormatException('log manifest version');
    revision = j['rev'] as int;
    pages.addAll([for (final p in j['pages'] as List) LogPage.fromJson(p as Map)]);
    gone.addAll(List<String>.from(j['gone'] as List? ?? const []));
    if (pages.isNotEmpty) _ids.addAll((await _readPage(pages.last)).map((r) => r['id'] as String));
  }

  Future<List<Json>> _readPage(LogPage p) async {
    final raw = await _store.read(p.name);
    if (raw == null) throw FormatException('missing log page ${p.name}');
    final rows = (jsonDecode(utf8.decode(raw)) as List).cast<Json>();
    if (rows.length != p.count) throw FormatException('damaged log page ${p.name}');
    return rows;
  }

  /// Every row once (first copy of an id). A page replaced by a newer manifest while
  /// reading makes the read reload and retry once.
  Future<List<Json>> readAll() => _reading(() async {
        final seen = <String>{};
        return [for (final p in pages) for (final r in await _readPage(p)) if (seen.add(r['id'] as String)) r];
      });

  Future<T> _reading<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on FormatException catch (e) {
      if (!e.message.startsWith('missing log page')) rethrow;
      await _load();
      return body();
    }
  }

  /// Pages whose time range overlaps [from, to): the day index for date recall.
  Future<List<Json>> readSpan(int from, int to) => _reading(() async => [
        for (final p in pages)
          if (p.last >= from && p.first < to)
            for (final r in await _readPage(p))
              if ((r['at'] as int) >= from && (r['at'] as int) < to) r,
      ]);

  String _name() => 'p${[for (var i = 0; i < 12; i++) _rng.nextInt(16).toRadixString(16)].join()}';

  /// Appends [rows] (each with a unique string 'id' and int 'at'). Rows already in
  /// the log are skipped. The last page is rewritten under a new name when it has
  /// room, so no page is ever modified in place.
  Future<void> append(List<Json> rows) async {
    // Validate and snapshot the batch first; one id with two payloads is refused.
    final batch = <String, String>{};
    for (final r in rows) {
      if (r['id'] is! String || r['at'] is! int) throw const FormatException('log row');
      final text = jsonEncode(r);
      if (utf8.encode(text).length > maxRowBytes) throw const FormatException('log row too large');
      final prior = batch[r['id']];
      if (prior != null && prior != text) throw const FormatException('one id, two payloads');
      batch[r['id'] as String] = text;
    }
    await _store.exclusive(() async {
      await _load();
      await _append([for (final e in batch.entries) if (!_ids.contains(e.key) && !gone.contains(e.key)) jsonDecode(e.value) as Json]);
    });
  }

  Future<void> _append(List<Json> fresh) async {
    if (fresh.isEmpty) return;
    final next = List<LogPage>.of(pages);
    final written = <String>[];
    var carry = <Json>[];
    String? replaced;
    if (next.isNotEmpty && next.last.bytes < pageBytes) {
      replaced = next.removeLast().name;
      carry = await _readPage(pages.last);
    }
    var current = carry;
    Future<void> flush() async {
      if (current.isEmpty) return;
      final bytes = utf8.encode(jsonEncode(current));
      final name = _name();
      await _store.write(name, bytes);
      written.add(name);
      final times = current.map((r) => r['at'] as int);
      next.add(LogPage(name, current.length, bytes.length, times.reduce(min), times.reduce(max)));
      current = [];
    }

    var size = utf8.encode(jsonEncode(current)).length;
    for (final r in fresh) {
      final add = utf8.encode(jsonEncode(r)).length + 1;
      if (current.isNotEmpty && size + add > pageBytes) {
        await flush();
        size = 2;
      }
      current.add(r);
      size += add;
    }
    await flush();
    await _store.write(manifestName, utf8.encode(jsonEncode({
      'v': 1, 'rev': revision + 1, 'pages': [for (final p in next) p.toJson()], 'gone': [...gone, ...?_erasing],
    })));
    // Committed. Only now does in-memory state move and the replaced page go.
    revision++;
    pages
      ..clear()
      ..addAll(next);
    _ids.addAll(fresh.map((r) => r['id'] as String));
    if (replaced != null) await _store.delete(replaced);
  }

  /// Permanent erase: rewrites every page holding one of [ids] without it, then
  /// switches the manifest. The erased text survives in no page.
  Set<String>? _erasing;
  Future<void> erase(Set<String> ids) => _store.exclusive(() async {
        await _load();
        _erasing = ids;
        try {
          await _erase(ids);
        } finally {
          _erasing = null;
        }
      });

  /// Replaces rows in place (same id, same position) in ONE manifest publication,
  /// so a crash leaves either every old row or every new one.
  Future<void> rewrite(Map<String, Json> rows) {
    // Validate and snapshot every input before the first page write.
    final fixed = <String, Json>{};
    for (final e in rows.entries) {
      final r = e.value;
      if (r['id'] != e.key || r['at'] is! int) throw const FormatException('rewrite row id');
      final text = jsonEncode(r);
      if (utf8.encode(text).length > maxRowBytes) throw const FormatException('log row too large');
      fixed[e.key] = jsonDecode(text) as Json;
    }
    return _store.exclusive(() async {
        await _load();
        await _erase(const {}, fixed);
      });
  }

  Future<void> _erase(Set<String> ids, [Map<String, Json> replace = const {}]) async {
    final next = <LogPage>[];
    final old = <String>[];
    var changed = false;
    for (final p in pages) {
      final rows = await _readPage(p);
      final kept = [for (final r in rows) if (!ids.contains(r['id'])) replace[r['id']] ?? r];
      if (kept.length == rows.length && !rows.any((r) => replace.containsKey(r['id']))) {
        next.add(p);
        continue;
      }
      changed = true;
      old.add(p.name);
      if (kept.isEmpty) continue;
      final bytes = utf8.encode(jsonEncode(kept));
      final name = _name();
      await _store.write(name, bytes);
      final times = kept.map((r) => r['at'] as int);
      next.add(LogPage(name, kept.length, bytes.length, times.reduce(min), times.reduce(max)));
    }
    if (!changed && gone.containsAll(ids)) return;
    for (final row in replace.values) {
      if (utf8.encode(jsonEncode(row)).length > maxRowBytes) throw const FormatException('log row too large');
    }
    await _store.write(manifestName, utf8.encode(jsonEncode({
      'v': 1, 'rev': revision + 1, 'pages': [for (final p in next) p.toJson()], 'gone': [...gone, ...?_erasing],
    })));
    revision++;
    pages
      ..clear()
      ..addAll(next);
    _ids.removeAll(ids);
    gone.addAll(ids);
    for (final name in old) {
      await _store.delete(name);
    }
  }
}
