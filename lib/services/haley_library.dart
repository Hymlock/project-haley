// Haley's library: one fixed place for everything she makes or saves, with
// readable automatic names, the prompt, model and date kept beside each file,
// search by what a file is about, an overview of what takes space, and cleanup
// suggestions that move files to Haley's own trash only after the owner's yes.
//
// Where things live: in the folder the owner chose at setup (Documents/Haley until one is
// chosen), by type and then by subject:
//   Pictures/Animals/Deer In Snow.png, Music/Country/..., Sounds, Recordings, Charts, Documents,
//   Videos, Workflows. Code has its own folder, Documents/Haley/Code, whatever was chosen.
// Pictures/Haley, Movies/Haley and Documents/Haley/Songs are where earlier builds kept things:
// still read, never written.
//
// The owner may rename, move and reorganise any of it, in any app (owner, Dec 13). A folder keeps
// what it is for in .haley-meta/folder.json inside it, so the next picture of an animal goes into
// "Wildlife" once "Animals" is called that. A file's label, <folder>/.haley-meta/<file>.json, has
// its size and fingerprint: a file that turns up without a label and a label without its file are
// matched by those, wherever the file went. Trash: Documents/Haley/.trash.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'haley_library_subjects.dart';

enum LibraryKind { pictures, videos, songs, sounds, recordings, charts, documents, code, workflows }

final class LibraryItem {
  const LibraryItem(this.file, this.kind, this.bytes, this.modified, this.meta);
  final File file;
  final LibraryKind kind;
  final int bytes;
  final DateTime modified;
  final Map<String, Object?> meta;

  String get name => file.path.replaceAll('\\', '/').split('/').last;
  String get prompt => '${meta['prompt'] ?? ''}';

  static final _ext = RegExp(r'\.[A-Za-z0-9]{1,5}$');

  /// What it is called: the owner's own name for the file once they gave it one, else what was asked for.
  String get title {
    final stem = name.replaceFirst(_ext, ''), mine = '${meta['name'] ?? ''}'.replaceFirst(_ext, '');
    return prompt.isEmpty || (mine.isNotEmpty && mine != stem) ? stem : prompt;
  }
}

final class CleanupSuggestion {
  const CleanupSuggestion(this.reason, this.items);
  final String reason;
  final List<LibraryItem> items;
  int get bytes => items.fold(0, (a, i) => a + i.bytes);
}

class HaleyLibrary {
  HaleyLibrary({required this.storageRoot, this.writeBytes, this.fileAction, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  /// The phone's shared storage (/storage/emulated/0 on Android).
  final Directory storageRoot;
  final Future<void> Function(String path,List<int> bytes)? writeBytes;
  final Future<void> Function(String action, String path, {String? to})? fileAction;

  /// Says which folder the owner chose, before each look.
  Future<void> Function(HaleyLibrary lib)? settle;
  String _relative(FileSystemEntity f) => f.path.substring(storageRoot.path.length+1).replaceAll('\\','/');
  final DateTime Function() _clock;

  /// The folder the owner chose, from the top of the phone's storage.
  String base = home;

  /// Folders chosen before: what is in them is still found.
  List<String> earlier = const [];

  static const home = 'Documents/Haley';
  static const names = {
    LibraryKind.pictures: 'Pictures',
    LibraryKind.videos: 'Videos',
    LibraryKind.songs: 'Music',
    LibraryKind.sounds: 'Sounds',
    LibraryKind.recordings: 'Recordings',
    LibraryKind.charts: 'Charts',
    LibraryKind.documents: 'Documents',
    LibraryKind.code: 'Code',
    LibraryKind.workflows: 'Workflows',
  };

  /// Copies made by "export everything": never items of their own.
  static const exports = 'Exports';

  static const _before = {
    'Pictures/Haley': LibraryKind.pictures,
    'Movies/Haley': LibraryKind.videos,
    '$home/Songs': LibraryKind.songs,
    '$home/Drive': LibraryKind.documents,
  };

  /// Places earlier builds used: emptied into the owner's folder.
  static Iterable<String> get before => _before.keys;

  static const spokenKinds = {
    LibraryKind.pictures: 'pictures',
    LibraryKind.videos: 'videos',
    LibraryKind.songs: 'songs',
    LibraryKind.sounds: 'sounds',
    LibraryKind.recordings: 'recordings',
    LibraryKind.charts: 'charts',
    LibraryKind.documents: 'documents',
    LibraryKind.code: 'coding projects',
    LibraryKind.workflows: 'workflows',
  };

  static const _meta = '.haley-meta';
  Directory get trash => Directory('${storageRoot.path}/Documents/Haley/.trash');

  /// Where a kind goes when the owner has not moved it.
  String place(LibraryKind k) => k == LibraryKind.code ? '$home/Code' : '$base/${names[k]}';
  /// Where a kind is now, as last seen: the owner may have renamed its folder.
  String placeNow(LibraryKind k) {
    final at = _seen[k.name];
    return at != null && (k == LibraryKind.code || at.startsWith('$base/')) ? at : place(k);
  }

  Map<String, String> _seen = const {};
  Directory folder(LibraryKind k) => Directory('${storageRoot.path}/${place(k)}');

  Future<void> ensureFolders() async {
    final now = await look();
    for (final k in LibraryKind.values) {
      await _kindFolder(now, k);
    }
  }

  // --------------------------------------------------------------- what is there

  /// How many things were not where their label is at the last look.
  int missing = 0;

  /// Inside Haley's folders, not taken elsewhere by the owner.
  bool holds(LibraryItem i) => {base, ...earlier, ..._before.keys, home}.any((b) => folderOf(i) == b || folderOf(i).startsWith('$b/'));

  /// Something Haley made or keeps, not a file the owner already had in the folder they chose.
  bool isHaleys(LibraryItem i) =>
      i.meta.isNotEmpty || {home, ..._before.keys}.any((b) => folderOf(i) == b || folderOf(i).startsWith('$b/'));

  static String shaOf(List<int> bytes) => '${sha256.convert(bytes)}';
  static String _norm(String p) => p.replaceAll('\\', '/');
  static String _last(String p) => _norm(p).split('/').last;
  static String _parent(String p) => _norm(p).substring(0, _norm(p).lastIndexOf('/'));
  String get _root => _norm(storageRoot.path);

  /// An item's folder, from the top of the phone's storage.
  String folderOf(LibraryItem i) => _parent(_relative(i.file));

  Future<Map<String, Object?>> _json(File f) async {
    try {
      final j = jsonDecode(await f.readAsString());
      return j is Map<String, Object?> ? j : const {};
    } on FormatException {
      return const {};
    } on FileSystemException {
      return const {};
    }
  }

  Future<void> _put(String path, Map<String, Object?> j) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    await f.writeAsString(jsonEncode(j), flush: true);
  }

  static String _labelOf(String file) => '${_parent(file)}/$_meta/${_last(file)}.json';

  /// Everything Haley keeps as it is now, following what the owner renamed or moved.
  Future<LibraryLook> look({bool everywhere = false}) async {
    await settle?.call(this);
    final found = LibraryLook();
    final root = _root;
    final labels = <String, Map<String, Object?>>{}; // the file a label belongs to -> the label
    final files = <(File, LibraryKind?)>[];
    final seen = <String>{};

    Future<void> walk(Directory d, LibraryKind? kind) async {
      final path = _norm(d.path);
      if (!seen.add(path)) return;
      final rel = path.substring(root.length + 1);
      final key = (await _json(File('$path/$_meta/folder.json')))['for'];
      if (key is String) {
        found.folders.putIfAbsent(key, () => path);
        kind = LibraryKind.values.asNameMap()[key.split('/').first] ?? kind;
      } else {
        final inside = kind;
        kind = _before[rel] ?? (rel == '$home/Code' ? LibraryKind.code : kind);
        for (final b in {base, ...earlier, home}) {
          for (final n in names.entries) {
            if (rel == '$b/${n.value}') kind = n.key;
          }
        }
        if (inside != null && kind == inside) found.theirs.add((path, inside));
      }
      final List<FileSystemEntity> children;
      try {
        children = await d.list(followLinks: false).toList();
      } on FileSystemException {
        return;
      }
      for (final e in children) {
        final name = _last(e.path);
        if (e is Directory && name == _meta) {
          try {
            await for (final m in e.list(followLinks: false)) {
              final n = _last(m.path);
              if (m is! File || !n.endsWith('.json') || n == 'folder.json') continue;
              final j = await _json(m);
              if (j['kind'] is String) labels['$path/${n.substring(0, n.length - 5)}'] = j;
            }
          } on FileSystemException {
            continue;
          }
        } else if (name.startsWith('.') || (e is Directory && kind == null && name == exports)) {
          continue;
        } else if (e is Directory) {
          await walk(e, kind);
        } else if (e is File) {
          files.add((e, kind));
        }
      }
    }

    for (final top in {base, ...earlier, ..._before.keys, home}) {
      final d = Directory('$root/$top');
      if (await d.exists()) await walk(d, null);
    }

    final here = {for (final f in files) _norm(f.$1.path)};
    final lost = {for (final l in labels.entries) if (!here.contains(l.key)) l.key: l.value};
    for (final (f, kind) in files) {
      final path = _norm(f.path);
      final st = await f.stat();
      var label = labels[path];
      if (label == null && lost.isNotEmpty) {
        final was = await _match(f, st.size, lost);
        if (was != null) {
          label = lost.remove(was)!;
          await _relabel(was, path, label);
        }
      }
      final k = LibraryKind.values.asNameMap()[label?['kind']] ?? kind;
      if (k != null) found.items.add(LibraryItem(f, k, st.size, st.modified, label ?? const {}));
    }
    await _searchPhone(found, lost, seen, everywhere);
    missing = lost.length;
    _seen = {for (final e in found.folders.entries) e.key: e.value.substring(root.length + 1)};
    return found;
  }

  Future<String?> _match(File f, int size, Map<String, Map<String, Object?>> lost) async {
    String? sha;
    for (final l in lost.entries) {
      if (l.value['bytes'] != size || l.value['sha'] is! String) continue;
      try {
        sha ??= '${await sha256.bind(f.openRead()).single}';
      } on FileSystemException {
        return null;
      }
      if (sha == l.value['sha']) return l.key;
    }
    return null;
  }

  Future<void> _relabel(String was, String now, Map<String, Object?> label) async {
    try {
      await _put(_labelOf(now), label);
      final old = File(_labelOf(was));
      if (await old.exists()) await old.delete();
    } on FileSystemException {
      // Found now all the same; the label follows when the folder can be written.
    }
  }

  /// Files the owner took out of Haley's folders altogether. Where each went is kept in one list, and
  /// the whole phone is searched for a missing one at most once a day.
  Future<void> _searchPhone(LibraryLook found, Map<String, Map<String, Object?>> lost, Set<String> done, bool everywhere) async {
    final root = _root;
    final list = File('$root/$base/$_meta/elsewhere.list');
    final away = {...await _json(list)};
    var changed = false;
    for (final e in [...away.entries]) {
      final label = e.value;
      if (label is! Map<String, Object?>) continue;
      final f = File('$root/${e.key}');
      final st = await f.stat();
      final k = LibraryKind.values.asNameMap()[label['kind']];
      if (k != null && st.type == FileSystemEntityType.file && st.size == label['bytes']) {
        found.items
          ..removeWhere((i) => _norm(i.file.path) == _norm(f.path))
          ..add(LibraryItem(f, k, st.size, st.modified, label));
      } else {
        // Moved again, or back: matched like any other lost one.
        away.remove(e.key);
        changed = true;
        final back = [for (final i in found.items) if (i.meta.isEmpty && i.bytes == label['bytes']) i];
        LibraryItem? home;
        for (final i in back) {
          if (await _match(i.file, i.bytes, {'': label}) != null) home = i;
        }
        if (home == null) {
          lost['$root/${e.key}'] = label;
          await _relabel('$root/${e.key}', '$root/$base/${_last(e.key)}', label);
        } else {
          await _relabel('$root/${e.key}', _norm(home.file.path), label);
          found.items
            ..remove(home)
            ..add(LibraryItem(home.file, k ?? home.kind, home.bytes, home.modified, label));
        }
      }
    }
    final now = _clock();
    final want = {
      for (final l in lost.entries)
        if (l.value['sha'] is String && (DateTime.tryParse('${l.value['looked']}')?.isBefore(now.subtract(const Duration(days: 1))) ?? true)) l.key: l.value,
    };
    if (everywhere && want.isNotEmpty) {
      Future<void> walk(Directory d, int depth) async {
        if (want.isEmpty || depth > 8 || done.contains(_norm(d.path))) return;
        try {
          await for (final e in d.list(followLinks: false)) {
            final name = _last(e.path);
            if (name.startsWith('.') || (depth == 0 && name == 'Android')) continue;
            if (e is Directory) {
              await walk(e, depth + 1);
            } else if (e is File) {
              final st = await e.stat();
              final was = await _match(e, st.size, want);
              if (was == null) continue;
              final label = {...want.remove(was)!}..remove('looked')..remove('looks');
              away[_relative(e)] = label;
              changed = true;
              final old = File(_labelOf(was));
              if (await old.exists()) await old.delete();
              found.items.add(LibraryItem(e, LibraryKind.values.byName('${label['kind']}'), st.size, st.modified, label));
            }
          }
        } on FileSystemException {
          return;
        }
      }

      await walk(Directory(root), 0);
      for (final w in want.entries) {
        final m = File(_labelOf(w.key));
        try {
          final looks = (w.value['looks'] as int? ?? 0) + 1;
          if (!await m.exists()) continue;
          // Looked for on five days and not on the phone: deleted.
          looks > 5 ? await m.delete() : await _put(m.path, {...w.value, 'looked': now.toIso8601String(), 'looks': looks});
        } on FileSystemException {
          continue;
        }
      }
    }
    if (!changed) return;
    try {
      await _put(list.path, away);
    } on FileSystemException {
      return;
    }
  }

  // ------------------------------------------------------------------ places

  Future<String> _kindFolder(LibraryLook now, LibraryKind k) async {
    final known = now.folders[k.name];
    if (known != null && (known.startsWith('$_root/$base/') || k == LibraryKind.code)) return known;
    final path = '$_root/${place(k)}';
    await _mark(now, k.name, path);
    return path;
  }

  File get _made => File('$_root/$base/$_meta/made.list');

  Future<void> _mark(LibraryLook now, String key, String path) async {
    await Directory(path).create(recursive: true);
    now.folders[key] = path;
    now.theirs.removeWhere((t) => t.$1 == path);
    try {
      await _put('$path/$_meta/folder.json', {'for': key});
      await _put(_made.path, {...await _json(_made), key: true});
    } on FileSystemException {
      // The folder works without its note; it just cannot be followed when renamed.
    }
  }

  /// The folder for something about [prompt]: one the owner made for it, else its subject's, under
  /// whatever name that has now. A subject folder the owner did away with is not made again.
  Future<String> _folderFor(LibraryLook now, LibraryKind kind, String prompt, String? about) async {
    final top = await _kindFolder(now, kind);
    if (kind == LibraryKind.code || kind == LibraryKind.workflows) return top;
    final words = HaleySubjects.words('$prompt ${about ?? ''}');
    for (final (path, k) in now.theirs) {
      if (k != kind || !path.startsWith('$_root/$base/')) continue;
      final name = HaleySubjects.words(_last(path));
      if (name.isNotEmpty && name.every(words.contains)) return path;
    }
    if (about == null) return top;
    final key = '${kind.name}/$about';
    final known = now.folders[key];
    if (known != null && known.startsWith('$_root/$base/')) return known;
    if ((await _json(_made)).containsKey(key)) {
      // Its folder is gone: go where the owner put the others like it.
      final where = <String, int>{};
      for (final i in now.items.where((i) => i.kind == kind && i.meta['about'] == about)) {
        final d = _parent(i.file.path);
        where[d] = (where[d] ?? 0) + 1;
      }
      if (where.isEmpty) return top;
      return (where.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
    }
    final path = '$top/$about';
    await _mark(now, key, path);
    return path;
  }

  // --------------------------------------------------- the owner's own order, by voice

  Future<void> _move(String from, String to) async {
    if (await FileSystemEntity.type('$_root/$to') != FileSystemEntityType.notFound) throw StateError('There is already something called ${_last(to)} there.');
    if (fileAction != null) return fileAction!(_parent('/$from') == _parent('/$to') ? 'rename' : 'move', from, to: to);
    await (await FileSystemEntity.isDirectory('$_root/$from') ? Directory('$_root/$from') : File('$_root/$from')).rename('$_root/$to');
  }

  /// Gives an item a name the owner said. Its label goes with it.
  Future<String> renameItem(LibraryItem i, String name) async {
    final ext = LibraryItem._ext.firstMatch(i.name)?[0] ?? '';
    final clean = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();
    final to = '${folderOf(i)}/$clean$ext';
    await _move(_relative(i.file), to);
    if (i.meta.isNotEmpty) await _relabel(_norm(i.file.path), '$_root/$to', i.meta);
    return '$clean$ext';
  }

  /// Puts items in a folder of the library by the name the owner said, made for them when there is
  /// none. Returns the folder.
  Future<String> moveItems(List<LibraryItem> items, String folder) async {
    final now = await look();
    final want = folder.toLowerCase();
    var to = (await folderNames())[want];
    if (to == null) {
      final top = (await _kindFolder(now, items.first.kind)).substring(_root.length + 1);
      to = '$top/${HaleySubjects.title(folder)}';
      if (fileAction != null) {
        await fileAction!('mkdir', to);
      } else {
        await Directory('$_root/$to').create(recursive: true);
      }
    }
    for (final i in items) {
      if (folderOf(i) == to) continue;
      await _move(_relative(i.file), '$to/${i.name}');
      if (i.meta.isNotEmpty) await _relabel(_norm(i.file.path), '$_root/$to/${i.name}', i.meta);
    }
    return to;
  }

  /// Renames a library folder. What it is for goes with it, so new things keep going there.
  Future<String?> renameFolder(String name, String to) async {
    final path = (await folderNames())[name.toLowerCase()];
    if (path == null) return null;
    final next = '${_parent('/$path').substring(1)}/${HaleySubjects.title(to)}';
    await _move(path, next);
    return next;
  }

  /// New contents for something Haley keeps up to date there (a workflow saved again).
  Future<void> update(LibraryItem i, List<int> bytes) async {
    await i.file.writeAsBytes(bytes, flush: true);
    await _put(_labelOf(_norm(i.file.path)), {...i.meta, 'bytes': bytes.length, 'sha': '${sha256.convert(bytes)}'});
  }

  /// The folder names as last read, for a request that is only being looked at.
  Map<String, String> known = const {};

  /// Folders in the library by the name they have now ("wildlife" -> its path from the storage root).
  Future<Map<String, String>> folderNames() async {
    final now = await look();
    return known = {
      for (final p in [for (final t in now.theirs) t.$1, ...now.folders.values]) _last(p).toLowerCase(): p.substring(_root.length + 1),
    };
  }

  // ------------------------------------------------------------------ names

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// "make a picture of a deer in snow" -> "Deer In Snow.png"; never a name that is taken.
  Future<String> readableName(LibraryKind kind, String ext, {String prompt = '', String name = '', String? folder}) async {
    var base = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (base.isEmpty) base = HaleySubjects.title(prompt);
    if (base.isEmpty) {
      final t = _clock();
      final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
      base = 'Haley ${spokenKinds[kind]!.replaceAll(RegExp(r's$'), '')}, ${_months[t.month - 1]} ${t.day} ${t.year} '
          '$h.${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
    }
    final dir = folder ?? this.folder(kind).path;
    final dot = ext.startsWith('.') ? ext : '.$ext';
    var out = '$base$dot';
    for (var i = 2; _saving.contains(File('$dir/$out').absolute.path) || await File('$dir/$out').exists(); i++) {
      out = '$base ($i)$dot';
    }
    return out;
  }

  // ------------------------------------------------------------------ saving

  // Name lookup yields to other saves. Reserve through metadata publication,
  // including while the Android writeNew bridge stages the file.
  static final _saving = <String>{};

  /// Files one thing Haley made: named, sorted and labelled. The one way anything gets into the
  /// library. [put] makes the new file at a path from the storage root. [id] says what it was filed
  /// from, [look] spares a second look when several are filed at once.
  Future<LibraryItem> file(LibraryKind kind, String ext, {
    required Future<LibraryCopy> Function(String path) put,
    String prompt = '',
    String name = '',
    String? about,
    String model = '',
    String source = '',
    String id = '',
    DateTime? at,
    LibraryLook? look,
    bool Function()? stillCurrent,
  }) async {
    final now = look ?? await this.look();
    final subject = about ?? HaleySubjects.of(kind, prompt.isEmpty ? name : prompt);
    final dir = await _folderFor(now, kind, prompt.isEmpty ? name : prompt, subject);
    while (true) {
      final called = await readableName(kind, ext, prompt: prompt, name: name, folder: dir);
      final f = File('$dir/$called');
      final key = f.absolute.path;
      if (!_saving.add(key)) continue;
      try {
        final LibraryCopy copy;
        try {
          // A private export can become stale while finding its destination.
          // Check at the last synchronous boundary before starting the write.
          if (stillCurrent?.call() == false) throw StateError('The export is no longer current.');
          copy = await put(_relative(f));
        } on PathExistsException {
          continue;
        }
        final meta = <String, Object?>{
          'kind': kind.name,
          if (prompt.isNotEmpty) 'prompt': prompt,
          if (model.isNotEmpty) 'model': model,
          if (source.isNotEmpty) 'source': source,
          if (id.isNotEmpty) 'id': id,
          'about': ?subject,
          'made': (at ?? _clock()).toIso8601String(),
          'name': called,
          'bytes': copy.size,
          'sha': copy.sha,
        };
        try {
          await _put(_labelOf(_norm(f.path)), meta);
        } on FileSystemException {
          // Filed under its own name all the same.
        }
        final st = await f.stat();
        final item = LibraryItem(f, kind, st.size, st.modified, meta);
        now.items.add(item);
        return item;
      } finally {
        _saving.remove(key);
      }
    }
  }

  /// Saves bytes into the library under a readable name, with metadata.
  Future<LibraryItem> save(LibraryKind kind, List<int> bytes, String ext, {
    String prompt = '', String name = '', String? about, String model = '', String source = '', String id = '', DateTime? at, LibraryLook? look,
    bool Function()? stillCurrent,
  }) =>
      file(kind, ext, put: (path) async {
        await write(path, bytes);
        return (size: bytes.length, sha: '${sha256.convert(bytes)}');
      },
          prompt: prompt, name: name, about: about, model: model, source: source, id: id, at: at, look: look, stillCurrent: stillCurrent);

  /// A new file at a path from the storage root; never over one that is there.
  Future<void> write(String path, List<int> bytes) async {
    if (writeBytes != null) return writeBytes!(path, bytes);
    final f = File('${storageRoot.path}/$path');
    await f.create(exclusive: true, recursive: true);
    await f.writeAsBytes(bytes, flush: true);
  }

  /// The folder something called [name] belongs in, made when it has to be.
  Future<String> placeFor(LibraryKind kind, String name) async =>
      (await _folderFor(await look(), kind, name, HaleySubjects.of(kind, name))).substring(_root.length + 1);

  /// Labels a file that is in its place already (one Android's folder grant wrote).
  Future<LibraryItem> record(File f, LibraryKind kind, {String prompt = '', String model = '', String source = ''}) async {
    final st = await f.stat();
    final meta = <String, Object?>{
      'kind': kind.name,
      if (prompt.isNotEmpty) 'prompt': prompt,
      if (model.isNotEmpty) 'model': model,
      if (source.isNotEmpty) 'source': source,
      'about': ?HaleySubjects.of(kind, prompt.isEmpty ? _last(f.path) : prompt),
      'made': _clock().toIso8601String(),
      'name': _last(f.path),
      'bytes': st.size,
      'sha': '${await sha256.bind(f.openRead()).single}',
    };
    await _put(_labelOf(_norm(f.path)), meta);
    return LibraryItem(f, kind, st.size, st.modified, meta);
  }

  // ------------------------------------------------------------------ reading

  /// What is Haley's. The owner's own files in the same folder can be found, but are never counted,
  /// tidied or deleted as if they were hers.
  Future<List<LibraryItem>> items([LibraryKind? only]) async =>
      [for (final i in (await look()).items) if ((only == null || i.kind == only) && isHaleys(i)) i];

  /// Items whose name or prompt best match the words, newest first among equals.
  Future<List<LibraryItem>> search(String words, {LibraryKind? kind, int limit = 5}) async {
    final want = HaleySubjects.words(words);
    if (want.isEmpty) return const [];
    var scored = _score(want, await look(), kind);
    // Not here, and something has left its place: look over the whole phone.
    if (missing > 0 && !scored.any((s) => s.$1 == want.length)) scored = _score(want, await look(everywhere: true), kind);
    scored.sort((a, b) => a.$1 != b.$1 ? b.$1.compareTo(a.$1) : b.$2.modified.compareTo(a.$2.modified));
    return [for (final s in scored.take(limit)) s.$2];
  }

  List<(int, LibraryItem)> _score(Set<String> want, LibraryLook now, LibraryKind? kind) {
    final scored = <(int, LibraryItem)>[];
    for (final i in now.items.where((i) => kind == null || i.kind == kind)) {
      // Its name, what was asked for, what it is about, and the folder the owner keeps it in.
      final hay = HaleySubjects.words('${i.name} ${i.prompt} ${i.meta['about'] ?? ''} ${_last(_parent(i.file.path))}');
      final score = want.where((w) => hay.any((h) => h.startsWith(w))).length;
      if (score > 0) scored.add((score, i));
    }
    return scored;
  }

  /// Count and size of each kind.
  Future<Map<LibraryKind, (int, int)>> overview() async {
    final out = <LibraryKind, (int, int)>{};
    for (final i in await items()) {
      final (n, b) = out[i.kind] ?? (0, 0);
      out[i.kind] = (n + 1, b + i.bytes);
    }
    return out;
  }

  // ------------------------------------------------------------------ cleanup

  /// Suggestions only; nothing moves until [moveToTrash] after the owner's yes.
  Future<List<CleanupSuggestion>> cleanupSuggestions() async {
    final all = await items();
    final out = <CleanupSuggestion>[];
    final leftovers = all.where((i) => i.bytes == 0 || RegExp(r'\.(?:part|tmp|crdownload)$').hasMatch(i.name)).toList();
    if (leftovers.isNotEmpty) out.add(CleanupSuggestion('empty or unfinished files', leftovers));
    // Exact duplicates: same size, then same bytes; the oldest copy stays.
    final bySize = <int, List<LibraryItem>>{};
    for (final i in all.where((i) => i.bytes > 0 && i.bytes <= 64 * 1024 * 1024 && i.kind != LibraryKind.code)) {
      (bySize[i.bytes] ??= []).add(i);
    }
    final dups = <LibraryItem>[];
    for (final group in bySize.values.where((g) => g.length > 1)) {
      DateTime made(LibraryItem i) => DateTime.tryParse('${i.meta['made'] ?? ''}') ?? i.modified;
      group.sort((a, b) => made(a).compareTo(made(b)));
      // Keep small fingerprints, never whole files. Verify matches byte for byte.
      final kept = <String, List<File>>{};
      for (final i in group) {
        final digest = await sha256.bind(i.file.openRead()).single;
        final matches = kept[digest.toString()] ??= [];
        var duplicate = false;
        for (final earlier in matches) {
          if (await _sameFileContents(earlier, i.file, i.bytes)) {
            duplicate = true;
            break;
          }
        }
        if (duplicate) {
          dups.add(i);
        } else {
          matches.add(i.file);
        }
      }
    }
    if (dups.isNotEmpty) out.add(CleanupSuggestion('exact duplicates (the oldest copy stays)', dups));
    final cutoff = _clock().subtract(const Duration(days: 90));
    final big = all.where((i) => i.bytes >= 200 * 1024 * 1024 && i.modified.isBefore(cutoff) && !dups.contains(i)).toList();
    if (big.isNotEmpty) out.add(CleanupSuggestion('large files not changed in three months', big));
    return out;
  }

  static Future<bool> _sameFileContents(File a, File b, int size) async {
    final left = await a.open();
    try {
      final right = await b.open();
      try {
        var remaining = size;
        while (remaining > 0) {
          final count = remaining.clamp(1, 64 * 1024);
          final x = await left.read(count);
          final y = await right.read(count);
          if (x.length != count || !_same(x, y)) return false;
          remaining -= count;
        }
        return await left.length() == size && await right.length() == size;
      } finally {
        await right.close();
      }
    } finally {
      await left.close();
    }
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Moves files to Haley's trash (recoverable); their metadata goes with them.
  Future<int> moveToTrash(List<LibraryItem> items) async {
    var moved = 0;
    for (final i in items) {
      final current = await i.file.stat();
      if (current.type != FileSystemEntityType.file || current.size != i.bytes ||
          current.modified != i.modified) {
        continue;
      }
      if(fileAction!=null){await fileAction!('trash',_relative(i.file));moved++;continue;}
      final dest = Directory('${trash.path}/${place(i.kind).replaceAll('/', '_')}');
      await dest.create(recursive: true);
      var target = '${dest.path}/${i.name}';
      for (var n = 2; await File(target).exists(); n++) {
        target = '${dest.path}/$n ${i.name}';
      }
      await i.file.rename(target);
      final meta = File('${i.file.parent.path}/$_meta/${i.name}.json');
      if (await meta.exists()) await meta.delete();
      moved++;
    }
    return moved;
  }

  Future<(int, int)> trashSize() async {
    final review = await reviewTrash();
    return (review.count, review.bytes);
  }

  /// Bind the confirmation to the reviewed paths, lengths and change times.
  Future<({int count, int bytes, String stamp})> reviewTrash() async {
    var n = 0, b = 0;
    final entries = <String>[];
    if (await trash.exists()) {
      await for (final e in trash.list(recursive: true, followLinks: false)) {
        if (e is Directory) continue;
        final st = await e.stat();
        entries.add(jsonEncode([e.path, st.size, st.modified.microsecondsSinceEpoch]));
        if (e is File && !['.origin', 'metadata'].contains(e.uri.pathSegments.last)) {
          n++;
          b += st.size;
        }
      }
    }
    entries.sort();
    return (count: n, bytes: b, stamp: sha256.convert(utf8.encode(jsonEncode(entries))).toString());
  }

  /// Permanently deletes Haley's trash (only after a fresh yes).
  Future<int> emptyTrash() async {
    final (n, _) = await trashSize();
    if (await trash.exists()) {
      if(fileAction!=null){await fileAction!('deleteForever',_relative(trash));}else{await trash.delete(recursive:true);}
    }
    return n;
  }

  static String size(int bytes) {
    if (bytes < 0) return 'size unknown'; // a provider left the size out
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// What was written: how big, and its SHA-256.
typedef LibraryCopy = ({int size, String sha});

/// The library as it was found at one moment.
class LibraryLook {
  final items = <LibraryItem>[];

  /// What a folder is for ("pictures", "pictures/Animals") -> where it is now.
  final folders = <String, String>{};

  /// Folders inside a kind's folder that the owner made.
  final theirs = <(String, LibraryKind)>[];
}
