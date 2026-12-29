// Everything Haley makes is put in the owner's folder by itself: sorted, named and labelled by
// HaleyLibrary (owner, Dec 13: "No, everything goes. It just has to be labeled and categorized
// correctly.").
//
// One path. A maker does not save anywhere itself: it either keeps its work in one of the [sources]
// below, or hands the bytes to [keep]. Whatever the sources hold and has not been filed yet is filed
// here: when something is made, at the start of either engine, when Haley's screen comes back, and
// when the owner picks a folder. So a thing made while the phone was locked, or before this existed,
// is filed as soon as it can be. What has been filed once is never filed again: a copy the owner
// deletes, renames or moves stays the way they left it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../pipeline_studio/studio_session.dart';
import '../widgets/chart_preview.dart' show renderChartPng;
import 'chart_data.dart';
import 'haley_artifact_store.dart';
import 'haley_library.dart';
import 'haley_media_studio_engine.dart' show haleyStudio;
import 'haley_output_history.dart';
import 'haley_storage.dart';

/// One thing waiting to be filed. [from] names a file in Haley's own storage for Android's side to
/// copy ("pictures:<id>", "studio:<file>"); otherwise [bytes] makes the contents.
class Made {
  const Made(this.id, this.kind, this.ext, {this.prompt = '', this.name = '', this.about, this.source = '', this.at, this.from, this.bytes, this.same = false, this.done, this.renewed = false, this.move, this.label = ''});
  final String id, ext, prompt, name, source;
  final LibraryKind kind;
  final String? about, from;
  final DateTime? at;
  final Future<Uint8List?> Function()? bytes;

  /// Skipped when the library already has exactly these bytes.
  final bool same;

  /// Set when the file is already on the phone, in a place Haley used before: it is moved, not copied.
  final File? move;

  /// The id its label keeps, when that is not [id].
  final String label;

  /// After it is filed.
  final Future<void> Function()? done;

  /// Saved again under the same name by the owner: the filed copy is brought up to date.
  final bool renewed;
}

class HaleyFiling {
  HaleyFiling({required this.lib, Map<String, Future<List<Made>> Function()>? sources, Future<Directory> Function()? own, this.channel = const MethodChannel('haley/files')})
      : _own = own ?? getApplicationSupportDirectory {
    this.sources = sources ?? {'pictures': _pictures, 'audio': _audio, 'studio': _studio, 'history': _history, 'charts': _charts, 'workflows': _workflows, 'earlier': _earlier, 'outbox': outbox, 'incoming': _incoming};
    lib.settle = _settle;
  }

  static final HaleyFiling instance = HaleyFiling(lib: haleyLibraryVoice.lib);

  final HaleyLibrary lib;
  final MethodChannel channel;
  final Future<Directory> Function() _own;

  /// Every place Haley's makers keep what they make.
  late final Map<String, Future<List<Made>> Function()> sources;

  static const basesKey = 'haley_library_folders_v1';

  /// Why nothing can be filed now, in words; null when it works.
  String? trouble;

  /// Files from now on: called once in each engine.
  void serve() {
    serving = true;
    haleyLibraryVoice
      ..trouble = (() => trouble)
      ..filedCopy = (word) async {
        await sync();
        const pictures = {'picture', 'image', 'photo'};
        final made = [
          for (final i in await lib.items())
            if ('${i.meta['id'] ?? ''}'.startsWith(word == null ? RegExp('pictures:|audio:') : pictures.contains(word) ? 'pictures:' : 'audio:')) i,
        ]..sort((a, b) => '${b.meta['made']}'.compareTo('${a.meta['made']}'));
        return made.firstOrNull;
      };
    const MethodChannel('haley/made').setMethodCallHandler((call) async => unawaited(sync()));
    unawaited(sync());
    // What the owner moved right out of Haley's folders is looked for when nothing waits for it.
    Timer(const Duration(minutes: 3), () => unawaited(lib.look(everywhere: true).then((_) {}, onError: (Object _) {})));
  }

  // ------------------------------------------------------------------ the folder

  /// The folder the owner chose, as Android has it now. One they chose before is still read.
  Future<void> _settle(HaleyLibrary lib) async {
    String? chosen;
    try {
      chosen = await channel.invokeMethod<String>('chosenFolder');
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final was = prefs.getStringList(basesKey) ?? const <String>[];
    final base = chosen == null || chosen.isEmpty ? HaleyLibrary.home : chosen;
    final all = [base, ...was.where((b) => b != base)].take(6).toList();
    if (all.join('\n') != was.join('\n')) await prefs.setStringList(basesKey, all);
    lib
      ..base = base
      ..earlier = all.sublist(1);
  }

  // ------------------------------------------------------------------ filing

  /// How often one thing could not be filed, for a reason that is its own.
  final Map<String, int> _failed = {};

  Future<void>? _running;
  bool _again = false;

  /// Files whatever has been made and not filed yet.
  Future<void> sync() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = () async {
      try {
        do {
          _again = false;
          await _locked(_sync);
        } while (_again);
      } finally {
        _running = null;
      }
    }();
  }

  /// The two engines never file the same thing twice.
  Future<void> _locked(Future<void> Function() work) async {
    if (!Platform.isAndroid) return work();
    const locks = MethodChannel('haley/queue_locks');
    const name = 'library-filing';
    String? token;
    for (var i = 0; token == null; i++) {
      if (i == 240) return;
      try {
        token = await locks.invokeMethod<String>('acquire', {'name': name});
      } on PlatformException {
        return;
      } on MissingPluginException {
        return;
      }
      if (token == null) await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    try {
      await work();
    } finally {
      unawaited(locks.invokeMethod<bool>('release', {'name': name, 'token': token}).catchError((Object _) => false));
    }
  }

  Future<File> _ledger() async => File('${(await _own()).path}/haley/filed.list');

  /// What has been filed before, by where it came from.
  Future<Set<String>> filed() async {
    try {
      return (await (await _ledger()).readAsLines()).toSet();
    } on Object {
      return {}; // none yet, or no storage of her own here
    }
  }

  Future<void> _sync() async {
    final before = await filed();
    final waiting = <Made>[];
    for (final s in sources.values) {
      try {
        waiting.addAll((await s()).where((m) => (m.renewed || !before.contains(m.id)) && (_failed[m.id] ?? 0) < 5));
      } on Object {
        continue; // Locked, or not there on this engine: next time.
      }
    }
    if (waiting.isEmpty) {
      if (_failed.isEmpty) trouble = null;
      return;
    }
    final look = await lib.look();
    final has = {for (final i in look.items) '${i.meta['id'] ?? ''}': i};
    final shas = {for (final i in look.items) i.meta['sha']};
    final ledger = await _ledger();
    await ledger.parent.create(recursive: true);
    var any = false;
    String? why;
    // Oldest first, so a name that is asked for twice counts up in the order they were made.
    waiting.sort((a, b) => (a.at ?? DateTime.now()).compareTo(b.at ?? DateTime.now()));
    for (final m in waiting) {
      try {
        final there = has[m.id];
        if (m.renewed) {
          final bytes = await m.bytes!();
          final sha = '${sha256.convert(bytes!)}';
          if (there != null) {
            if (there.meta['sha'] != sha) await lib.update(there, bytes);
            continue;
          }
          // Filed like this before and since deleted by the owner; changed and saved again, it comes back.
          if (before.contains('${m.id}#$sha')) continue;
        }
        if (there == null) {
          LibraryItem? item;
          if (m.move != null) {
            item = await lib.file(m.kind, m.ext, look: look, prompt: m.prompt, name: m.name, about: m.about, source: m.source, id: m.label, at: m.at, put: (path) async {
              final to = File('${lib.storageRoot.path}/$path');
              if (await to.exists()) throw PathExistsException(path, const OSError());
              await to.parent.create(recursive: true);
              await m.move!.rename(to.path);
              return (size: await to.length(), sha: '${await sha256.bind(to.openRead()).single}');
            });
          } else if (m.from != null) {
            item = await lib.file(m.kind, m.ext, look: look, prompt: m.prompt, name: m.name, about: m.about, source: m.source, id: m.id, at: m.at, put: (path) async {
              final r = await channel.invokeMapMethod<String, Object?>('copyIn', {'from': m.from, 'path': path, 'at': m.at?.millisecondsSinceEpoch});
              return (size: r!['size']! as int, sha: '${r['sha']}');
            });
          } else {
            final bytes = await m.bytes?.call();
            if (bytes == null) throw StateError('nothing to file');
            if (!m.same || !shas.contains('${sha256.convert(bytes)}')) {
              item = await lib.save(m.kind, bytes, m.ext, look: look, prompt: m.prompt, name: m.name, about: m.about, source: m.source, id: m.id, at: m.at);
            }
          }
          if (item != null) shas.add(item.meta['sha']);
        }
        final line = m.renewed ? '${m.id}#${sha256.convert((await m.bytes!())!)}' : m.id;
        await ledger.writeAsString('$line\n', mode: FileMode.append, flush: true);
        await m.done?.call();
        any = true;
        _failed.remove(m.id);
      } on Object catch (e) {
        final locked = e is PlatformException && '${e.message}'.contains('Unlock');
        if (!locked) _failed[m.id] = (_failed[m.id] ?? 0) + 1;
        why ??= switch (e) {
          PlatformException(:final message) when '$message'.contains('Unlock') => 'Unlock the phone and I will file the rest.',
          PlatformException() || FileSystemException() => 'I could not write to your folder. Check all-files access for Haley in Permissions.',
          _ => 'One thing I made could not be filed.',
        };
      }
    }
    trouble = why;
    if (any) HaleyOutputHistory.instance.changed();
  }

  // ------------------------------------------------------------------ for makers

  /// For a maker to say something new is there: in its own place, or these [bytes]. Never waits and
  /// never fails what was asked for.
  static void made({LibraryKind? kind, List<int>? bytes, String ext = '', String title = '', String source = '', bool same = false}) {
    if (bytes == null) {
      if (serving) unawaited(instance.sync().catchError((Object _) {}));
      return;
    }
    // Kept even when nothing files yet in this engine: the next start files it.
    unawaited(instance.keep(kind!, bytes, ext, name: title, source: source, same: same, file: serving).catchError((Object _) {
      instance.trouble = 'Something I made could not be kept. Check the free space on the phone.';
    }));
  }

  /// Set once an engine files what it makes (not in a test of something else).
  static bool serving = false;

  /// Keeps [bytes] as something Haley made. They wait in her own storage until they are filed, so
  /// nothing is lost when the folder cannot be written just now.
  Future<void> keep(LibraryKind kind, List<int> bytes, String ext, {String prompt = '', String name = '', String source = '', bool same = false, bool file = true}) async {
    final dir = Directory('${(await _own()).path}/haley/outbox');
    await dir.create(recursive: true);
    final id = '${DateTime.now().microsecondsSinceEpoch}-${sha256.convert(bytes).toString().substring(0, 8)}';
    await File('${dir.path}/$id.$ext').writeAsBytes(bytes, flush: true);
    final note = File('${dir.path}/$id.tmp');
    await note.writeAsString(jsonEncode({'kind': kind.name, 'ext': ext, 'prompt': prompt, 'name': name, 'source': source, 'same': same}), flush: true);
    await note.rename('${dir.path}/$id.json');
    if (file) await sync();
  }

  Future<List<Made>> outbox() async {
    final dir = Directory('${(await _own()).path}/haley/outbox');
    if (!await dir.exists()) return const [];
    final out = <Made>[];
    await for (final f in dir.list()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      final id = f.uri.pathSegments.last.replaceFirst('.json', '');
      final Map<String, Object?> j;
      try {
        j = jsonDecode(await f.readAsString()) as Map<String, Object?>;
      } on Object {
        continue; // One unreadable note never holds up the rest.
      }
      final body = File('${dir.path}/$id.${j['ext']}');
      out.add(Made('outbox:$id', LibraryKind.values.byName('${j['kind']}'), '${j['ext']}',
          prompt: '${j['prompt']}', name: '${j['name']}', source: '${j['source']}', same: j['same'] == true,
          at: DateTime.fromMicrosecondsSinceEpoch(int.parse(id.split('-').first)),
          bytes: () async => await body.exists() ? body.readAsBytes() : null,
          done: () async {
            await f.delete();
            if (await body.exists()) await body.delete();
          }));
    }
    return out;
  }

  /// Files from the owner's computer (HaleyFileDrop) or the web (HaleyWebDownload), whole and
  /// waiting: "<when>-<their name>", with a w after the time for the web.
  Future<List<Made>> _incoming() async {
    final dir = Directory('${(await _own()).path}/haley/incoming');
    if (!await dir.exists()) return const [];
    // Half a file from a transfer that died with the app.
    await for (final f in dir.list()) {
      try {
        if (f is File && f.path.endsWith('.part') && DateTime.now().difference(await f.lastModified()).inHours >= 1) await f.delete();
      } on Object {
        // Next time.
      }
    }
    return [
      await for (final f in dir.list())
        if (f is File && !f.path.endsWith('.part'))
          if (f.uri.pathSegments.last case final file)
            if (RegExp(r'^(\d+)(w?)-(.*?)(?:\.([A-Za-z0-9]{1,8}))?$').firstMatch(file) case final m?)
              Made('incoming:$file', kindOf(m[4] ?? ''), m[4] ?? 'bin',
                  name: m[3]!, source: m[2] == 'w' ? 'The web' : 'My computer', at: DateTime.fromMicrosecondsSinceEpoch(int.parse(m[1]!)),
                  from: 'incoming:$file', done: () async => f.delete()),
    ];
  }

  /// Where a file someone else made belongs, by what it is.
  static LibraryKind kindOf(String ext) => switch (ext.toLowerCase()) {
        'jpg' || 'jpeg' || 'png' || 'gif' || 'webp' || 'heic' || 'heif' || 'bmp' || 'svg' || 'avif' => LibraryKind.pictures,
        'mp4' || 'mkv' || 'mov' || 'webm' || 'avi' || 'm4v' || '3gp' => LibraryKind.videos,
        'mp3' || 'flac' || 'm4a' || 'ogg' || 'opus' || 'aac' || 'wma' => LibraryKind.songs,
        'wav' || 'aif' || 'aiff' => LibraryKind.sounds,
        'dart' || 'py' || 'js' || 'ts' || 'java' || 'kt' || 'c' || 'cpp' || 'h' || 'cs' || 'rs' || 'go' || 'php' || 'rb' || 'sh' || 'ps1' || 'sql' || 'html' || 'css' => LibraryKind.code,
        _ => LibraryKind.documents,
      };

  /// The folder, inside the one the owner chose, for a document called [name] that is written there
  /// by Android's folder grant; '' when it has no place of its own.
  static Future<String> documentFolder(String name) async {
    if (!serving) return '';
    final lib = instance.lib;
    try {
      final dir = await lib.placeFor(LibraryKind.documents, name);
      return dir.startsWith('${lib.base}/') ? dir.substring(lib.base.length + 1) : '';
    } on Object {
      return '';
    }
  }

  /// Labels a document Android's folder grant has just written in the owner's folder.
  static Future<void> documentSaved(String folder, String name, {String source = 'Documents'}) async {
    if (!serving) return;
    final lib = instance.lib;
    try {
      await lib.record(File('${lib.storageRoot.path}/${lib.base}/${folder.isEmpty ? '' : '$folder/'}$name'), LibraryKind.documents, source: source);
    } on Object {
      return; // It is saved and has its name; only the label is missing.
    }
  }

  // ------------------------------------------------------------------ the filed copy

  /// The filed copy of one made thing, wherever the owner has it.
  Future<LibraryItem?> copyOf(String id) async {
    for (final i in await lib.items()) {
      if (i.meta['id'] == id) return i;
    }
    return null;
  }

  /// The owner deleted the thing itself: its copy goes to the trash.
  Future<void> drop(String id) async {
    final copy = await copyOf(id);
    // Only inside Haley's folders: one the owner took elsewhere is theirs.
    if (copy != null && lib.holds(copy)) await lib.moveToTrash([copy]);
  }

  // History survives the outbox. Recheck membership when reading the bytes.
  Future<List<Made>> _history() async {
    final rows = <Made>[];
    final studio = StudioSession.instance;
    await studio.load();
    final history = Directory(
      '${(await getApplicationSupportDirectory()).path}/studio_history',
    );
    for (final run in studio.history) {
      for (var i = 0; i < run.pictures.length; i++) {
        final index = i;
        final title = '${run.name} ${index + 1}';
        final m = Made(
          'history:${run.when.microsecondsSinceEpoch}:$index',
          LibraryKind.pictures,
          'png',
          name: title,
          same: true,
          at: run.when,
          source: 'Pipeline Studio',
          bytes: () async {
            if (!studio.history.contains(run)) return null;
            final file = File(run.pictures[index]);
            if (file.parent.absolute.path != history.absolute.path ||
                await FileSystemEntity.isLink(file.path))
              return null;
            return file.readAsBytes();
          },
        );
        rows.add(m);
      }
    }
    return rows;
  }

  // ------------------------------------------------------------------ sources

  static Future<List<Map<Object?, Object?>>> _catalog(String channel) async =>
      [...((await MethodChannel(channel).invokeMethod<Object?>('list', {'limit': 100000})) as List? ?? const []).whereType<Map<Object?, Object?>>()];

  static DateTime _at(Map<Object?, Object?> e) => DateTime.fromMillisecondsSinceEpoch((e['createdAt']! as num).toInt());

  static Future<List<Made>> _pictures() async => [
        for (final e in await _catalog('com.local.haley/generated_images'))
          if ('${e['label'] ?? ''}'.startsWith(HaleyOutputHistory.sentryName))
            Made('pictures:${e['id']}', LibraryKind.pictures, 'png', from: 'pictures:${e['id']}', at: _at(e), about: 'Sentry', source: 'Sentry', prompt: '${e['label']}', name: sentryFile(_at(e)))
          else
            Made('pictures:${e['id']}', LibraryKind.pictures, 'png', from: 'pictures:${e['id']}', at: _at(e), source: 'Haley', prompt: '${e['label'] ?? ''}'),
      ];

  /// "2026-12-13 14-05 Motion detected".
  static String sentryFile(DateTime t) {
    String two(int n) => '$n'.padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}-${two(t.minute)} Motion detected';
  }

  static Future<List<Made>> _audio() async => [
        for (final e in await _catalog('com.local.haley/generated_audio'))
          Made('audio:${e['id']}', '${e['label'] ?? ''}'.toLowerCase().contains('song') || ((e['seconds'] as num?) ?? 0) > 12 ? LibraryKind.songs : LibraryKind.sounds, 'wav',
              from: 'audio:${e['id']}', at: _at(e), source: 'Haley', prompt: '${e['label'] ?? ''}'),
      ];

  /// Recordings and edits. Not what was opened from the phone, nor an unchanged copy of a sound that
  /// is filed already.
  static Future<List<Made>> _studio() async {
    final items = await haleyStudio.loadItems();
    final out = <Made>[];
    for (final i in items) {
      if (i.origin != 'recording' && i.origin != 'edit') continue;
      final f = File(i.path);
      if (!await f.exists()) continue;
      var first = i;
      for (var n = 0; n < 50; n++) {
        final up = items.where((p) => p.path == first.parent).firstOrNull;
        if (up == null) break;
        first = up;
      }
      final ext = i.path.split('.').last.toLowerCase();
      final kind = i.isVideo ? LibraryKind.videos : first.origin == 'recording' ? LibraryKind.recordings : LibraryKind.songs;
      out.add(Made('studio:${i.path}', kind, ext, from: 'studio:${i.file}', at: i.created, source: 'Studio', name: i.title));
      for (final (end, what) in const [('.transcript.txt', 'transcript'), ('.notes.md', 'notes')]) {
        final extra = File('${i.path}$end');
        if (await extra.exists()) {
          out.add(Made('studio:${i.path}$end', LibraryKind.documents, end.split('.').last, from: 'studio:${i.file}$end', at: i.created, source: 'Studio', name: '${i.title} $what'));
        }
      }
    }
    return out;
  }

  static Future<List<Made>> _charts() async {
    final out = <Made>[];
    for (final c in await HaleyArtifactStore().list()) {
      final title = c.data.title.isEmpty ? c.source.name : c.data.title;
      out
        ..add(Made('chart:${c.id}:png', LibraryKind.charts, 'png', at: c.savedAt, source: c.source.name, name: title,
            bytes: () => renderChartPng(c.data, c.data.capture, sourceLabel: 'Source: ${c.source.describe}')))
        ..add(Made('chart:${c.id}:csv', LibraryKind.charts, 'csv', at: c.savedAt, source: c.source.name, name: title,
            bytes: () async => utf8.encode(chartCsv(c.data))));
    }
    return out;
  }

  static String chartCsv(ChartData d) {
    String cell(Object? v) {
      final s = '${v ?? ''}';
      return RegExp(r'[",\r\n]').hasMatch(s) ? '"${s.replaceAll('"', '""')}"' : s;
    }

    final labels = <String>{for (final s in d.series) for (final p in s.points) p.label};
    return [
      [d.categoryLabel, for (final s in d.series) s.unit == null ? s.name : '${s.name} (${s.unit})'].map(cell).join(','),
      for (final l in labels)
        [l, for (final s in d.series) s.points.where((p) => p.label == l).firstOrNull?.value].map(cell).join(','),
    ].join('\r\n');
  }

  /// What earlier builds and the camera put in Pictures/Haley, Movies/Haley and the like. A file the
  /// owner puts back there afterwards stays.
  Future<List<Made>> _earlier() async => [
        for (final i in (await lib.look()).items)
          if (HaleyLibrary.before.contains(lib.folderOf(i)))
            Made('earlier:${lib.folderOf(i)}/${i.name}', i.kind, i.name.contains('.') ? i.name.split('.').last : 'bin',
                move: i.file,
                label: '${i.meta['id'] ?? ''}',
                prompt: i.prompt,
                name: i.name.contains('.') ? i.name.substring(0, i.name.lastIndexOf('.')) : i.name,
                about: i.meta['about'] as String? ?? (i.name.startsWith(RegExp('Haley (?:photo|video)')) ? 'Camera' : null),
                source: '${i.meta['source'] ?? 'Haley'}',
                at: DateTime.tryParse('${i.meta['made']}') ?? i.modified),
      ];

  static Future<List<Made>> _workflows() async => [
        for (final w in (await StudioSession.instance.savedWires()).entries)
          Made('workflow:${w.key}', LibraryKind.workflows, 'json', source: 'Pipeline Studio', name: w.key, renewed: true, bytes: () async => utf8.encode(w.value)),
      ];
}
