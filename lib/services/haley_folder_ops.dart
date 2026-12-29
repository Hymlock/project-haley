// Approved-folder operations: list everything (sorted, subfolders, a real
// count), rename, copy, move, delete, make a folder and make a blank
// spreadsheet. Every write is read back to the owner and waits for their own
// yes (a fresh voice turn or a tap), expires after two minutes, and never
// overwrites: the native side refuses an existing name. Names come from the
// owner's words matched against the real listing, never guessed.
import 'haley_filing.dart';
import 'haley_experience.dart';
import 'haley_name_match.dart';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'haley_batch_files.dart';
import 'routine_dispatch.dart' show ConfirmationSource;

final class FolderEntry {
  const FolderEntry(this.path, {this.directory = false, this.size = 0, this.openKey, this.writeKey});
  final String path;
  final bool directory;
  final int size;
  final String? openKey, writeKey;
  String get name => path.split('/').last;
  String get parent => path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';
}

final class FolderListing {
  const FolderListing(this.entries, this.total,
      {this.more = false, this.tree, this.generation, this.writable = false});
  final bool writable;
  final List<FolderEntry> entries;
  final int total;
  final bool more;
  final String? tree;
  final int? generation;
  Iterable<FolderEntry> get files => entries.where((e) => !e.directory);
  Iterable<FolderEntry> get folders => entries.where((e) => e.directory);
}

/// What happened, said to the owner. [waitForOwner] means a read-back is pending.
final class FolderResult {
  const FolderResult(this.ok, this.spoken, {this.waitForOwner = false});
  final bool ok;
  final String spoken;
  final bool waitForOwner;
}

enum FolderOpKind { rename, copy, move, delete, newFolder, newSheet, newText, batch }

final class _Pending {
  _Pending(this.token, this.kind, this.args, this.expires, {this.batch, this.receipt});
  final String token;
  final FolderOpKind kind;
  final Map<String, Object?> args;
  final DateTime expires;
  final BatchPlan? batch;
  final FolderListing? receipt;
}

final class HaleyFolderOps {
  HaleyFolderOps({MethodChannel? channel, DateTime Function()? clock, Random? random})
      : _channel = channel ?? const MethodChannel('haley/files'),
        _clock = clock ?? DateTime.now,
        _random = random ?? Random.secure();

  static final instance = HaleyFolderOps();
  static const confirmWindow = Duration(minutes: 2);

  final MethodChannel _channel;
  final DateTime Function() _clock;
  final Random _random;
  _Pending? _pending;
  FolderListing? _last;

  bool get hasPending => _pending != null && !_clock().isAfter(_pending!.expires);

  /// What the waiting read-back would do, so its yes can be matched to that action.
  FolderOpKind? get pendingKind => hasPending ? _pending!.kind : null;

  /// What a waiting change to many files is.
  BatchOp? get pendingBatch => hasPending ? _pending!.batch?.op : null;

  // ------------------------------------------------------------------ listing

  /// Null with [why] set when the folder cannot be read.
  Future<({FolderListing? listing, String? why})> list({String folder = ''}) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('listTree', {'folder': folder});
      final items = raw?['items'];
      if (items is! List) return (listing: null, why: 'I could not read your Haley folder.');
      final listing = FolderListing([
        for (final i in items)
          if (i is Map && i['path'] is String)
            FolderEntry(i['path'] as String, directory: i['directory'] == true, size: (i['size'] as num?)?.toInt() ?? 0, openKey: i['openKey'] is String ? i['openKey'] as String : null,
                writeKey: i['writeKey'] is String ? i['writeKey'] as String : null),
      ], (raw?['total'] as num?)?.toInt() ?? items.length, more: raw?['more'] == true,
          tree: raw?['receiptTree'] is String ? raw!['receiptTree'] as String : null,
          generation: (raw?['receiptGeneration'] as num?)?.toInt(),
          writable: raw?['receiptWritable'] == true);
      if (folder.isEmpty) _last = listing;
      return (listing: listing, why: null);
    } on PlatformException catch (e) {
      return (
        listing: null,
        why: switch (e.code) {
          'FOLDER_REQUIRED' || 'REVOKED' => 'Choose a folder for Haley in Permissions first.',
          'LOCKED' => 'Unlock the phone so I can look in your folder.',
          'NOT_FOUND' => 'There is no folder called $folder in your Haley folder.',
          _ => 'I could not read your Haley folder.',
        },
      );
    } on MissingPluginException {
      return (listing: null, why: 'Folder access is not in this build.');
    }
  }

  /// A short spoken summary: how many files and folders, then names in order.
  static String describe(FolderListing l, {String folder = ''}) {
    final where = folder.isEmpty ? 'your Haley folder' : folder;
    if (l.total == 0) return '$where is empty.';
    final files = l.files.length, folders = l.folders.length;
    final count = [
      if (files > 0) '$files ${files == 1 ? 'file' : 'files'}',
      if (folders > 0) '$folders ${folders == 1 ? 'folder' : 'folders'}',
    ].join(' and ');
    final names = l.entries.take(25).map((e) => e.directory ? '${e.path} (folder)' : e.path).join(', ');
    final rest = l.total > 25 ? ', and ${l.total - 25} more' : '';
    return '$where has $count: $names$rest.';
  }

  static String _norm(String s) => s
      .toLowerCase()
      .replaceFirst(RegExp(r'\.[a-z0-9]{1,5}$'), '')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim();

  /// The one entry the owner meant: exact path, exact name, then the same words
  /// (case, spaces and extension ignored). Several or none: asks back.
  static ({FolderEntry? hit, String? ask, List<String> several}) find(FolderListing l, String spoken, {bool? directory}) {
    final want = spoken.trim().replaceAll(RegExp(r'^(?:the |my )'), '').replaceAll(RegExp(r' (?:file|folder|document)$'), '');
    final pool = l.entries.where((e) => directory == null || e.directory == directory).toList();
    for (final test in <bool Function(FolderEntry)>[
      (e) => e.path == want,
      (e) => e.name == want,
      (e) => e.path.toLowerCase() == want.toLowerCase() || e.name.toLowerCase() == want.toLowerCase(),
      (e) => _norm(e.name) == _norm(want) || _norm(e.path) == _norm(want),
    ]) {
      final hits = pool.where(test).toList();
      if (hits.length == 1) return (hit: hits.single, ask: null, several: const []);
      if (hits.length > 1) {
        return (hit: null, ask: 'More than one item matches "$want": ${hits.take(5).map((h) => h.path).join(', ')}. Which one?', several: [for (final h in hits) h.path]);
      }
    }
    final kind = directory == true ? 'folder' : 'file';
    // "Not there" only after a complete look: a listing that stopped early says so.
    return (hit: null, ask: l.more
        ? 'I could not find a $kind called "$want" in the part of your Haley folder I could check. It has more than I can list at once; say the folder it is in.'
        : 'I could not find a $kind called "$want" in your Haley folder.', several: const []);
  }

  Future<({FolderEntry? hit, String? ask, List<String> several})> _locate(String spoken, {bool? directory}) async {
    final r = await list();
    if (r.listing == null) return (hit: null, ask: r.why, several: const <String>[]);
    return _match(r.listing!, spoken, directory: directory);
  }

  Future<({FolderEntry? hit, String? ask, List<String> several})> _match(
      FolderListing listing, String spoken, {bool? directory}) async {
    final names = HaleyNameMatch.instance;
    final heard = spoken.trim();
    final found = find(listing, heard, directory: directory);
    final asked = _asked;
    _asked = null;
    if (found.hit != null) {
      // The answer to "which one?" names the full path: that is the one from then on.
      if (asked != null && asked.several.contains(found.hit!.path)) await names.remember('haley_file', asked.heard, found.hit!.path);
      return found;
    }
    if (found.several.isEmpty) return found;
    final before = await names.taught('haley_file', heard);
    if (found.several.contains(before)) return find(listing, before!, directory: directory);
    _asked = (heard: heard, several: found.several);
    return found;
  }

  ({String heard, List<String> several})? _asked;

  // ------------------------------------------------------------------ read-backs

  String _token() => List.generate(12, (_) => _random.nextInt(16).toRadixString(16)).join();

  FolderResult _readBack(FolderOpKind kind, Map<String, Object?> args, String spoken, {BatchPlan? batch, FolderListing? receipt}) {
    final token = _token();
    _pending = _Pending(token, kind, args, _clock().add(confirmWindow), batch: batch, receipt: receipt);
    return FolderResult(true, spoken, waitForOwner: true);
  }

  static String _where(String folder) => folder.isEmpty ? 'the main Haley folder' : 'the $folder folder';

  Future<({FolderListing? listing, String? why})> _reviewWriteFolder() async {
    final r = await list();
    final l = r.listing;
    if (l == null) return r;
    if (!l.writable) {
      return (listing: null, why: 'Choose a folder for Haley in Permissions first.');
    }
    if (l.tree == null || l.tree!.isEmpty || l.generation == null) {
      return (listing: null, why: 'I could not verify the folder. Nothing was queued.');
    }
    return r;
  }

  static const _unverifiedSelection = FolderResult(
      false, 'I could not verify the selected file or folder. Nothing was queued.');

  Future<FolderResult> prepareRename(String file, String to) async {
    drop();
    final name = to.trim();
    if (name.isEmpty) return const FolderResult(false, 'Say the new name.');
    final r = await _reviewWriteFolder();
    final l = r.listing;
    if (l == null) return FolderResult(false, r.why!);
    final found = await _match(l, file);
    final src = found.hit;
    if (src == null) return FolderResult(false, found.ask!);
    if (!_receiptKey(src.writeKey)) return _unverifiedSelection;
    final keepExt = !src.directory && !name.contains('.') && src.name.contains('.');
    final full = keepExt ? '$name.${src.name.split('.').last}' : name;
    return _readBack(FolderOpKind.rename, {
      'path': src.path, 'to': full, 'sourceKey': src.writeKey,
      if (src.directory) 'sourceDirectory': true,
    }, 'Rename "${src.path}" to "$full"? Say yes to rename.', receipt: l);
  }

  Future<FolderResult> prepareTransfer(String file, String toFolder, {required bool move}) async {
    drop();
    final r = await _reviewWriteFolder();
    final l = r.listing;
    if (l == null) return FolderResult(false, r.why!);
    final found = await _match(l, file, directory: false);
    final src = found.hit;
    if (src == null) return FolderResult(false, found.ask!);
    if (!_receiptKey(src.writeKey)) return _unverifiedSelection;
    FolderEntry? target;
    if (!_mainNames.contains(toFolder.trim().toLowerCase())) {
      final d = await _match(l, toFolder, directory: true);
      target = d.hit;
      if (target == null) return FolderResult(false, d.ask!);
      if (!_receiptKey(target.writeKey)) return _unverifiedSelection;
    }
    final dest = target?.path ?? '';
    if (dest == src.parent) return FolderResult(false, '${src.name} is already in ${_where(dest)}.');
    final verb = move ? 'Move' : 'Copy';
    final extra = move ? '' : ' The original stays where it is.';
    return _readBack(move ? FolderOpKind.move : FolderOpKind.copy, {
      'path': src.path, 'toFolder': dest, 'sourceKey': src.writeKey,
      if (target != null) 'destKey': target.writeKey,
    }, '$verb "${src.path}" to ${_where(dest)}?$extra Say yes to ${verb.toLowerCase()}.', receipt: l);
  }

  Future<FolderResult> prepareDelete(String item) async {
    drop();
    if (HaleyExperience.locked) return const FolderResult(false, 'Unlock the phone to review a deletion.');
    final reviewed = await _reviewWriteFolder();
    final listing = reviewed.listing;
    if (listing == null) return FolderResult(false, reviewed.why!);
    final found = await _match(listing, item);
    final source = found.hit;
    if (source == null) return FolderResult(false, found.ask!);
    if (!_receiptKey(source.writeKey)) return _unverifiedSelection;
    if (HaleyExperience.locked) return const FolderResult(false, 'Unlock the phone to review a deletion.');
    final what = source.directory ? 'the empty folder ' : '';
    return _readBack(FolderOpKind.delete, {
      'path': source.path,
      'sourceKey': source.writeKey,
      if (source.directory) 'sourceDirectory': true,
    }, 'Delete $what"${source.path}"? This cannot be undone. Say yes to delete it.', receipt: listing);
  }

  Future<FolderResult> prepareNewFolder(String name, {String inFolder = ''}) async {
    final clean = name.trim();
    if (clean.isEmpty) return const FolderResult(false, 'Say a name for the new folder.');
    final parent = await _parent(inFolder);
    if (parent.ask != null) return FolderResult(false, parent.ask!);
    return _readBack(FolderOpKind.newFolder, {'folder': parent.path, 'name': clean},
        'Make a new folder called "$clean" in ${_where(parent.path)}? Say yes to make it.');
  }

  Future<FolderResult> prepareNewSheet(String name, {String inFolder = ''}) async {
    var clean = name.trim().replaceFirst(RegExp(r'\.xlsx$', caseSensitive: false), '');
    if (clean.isEmpty) return const FolderResult(false, 'Say a name for the new spreadsheet.');
    clean = '$clean.xlsx';
    final parent = await _parent(inFolder);
    if (parent.ask != null) return FolderResult(false, parent.ask!);
    final clash = _last?.entries.any((e) => e.parent == parent.path && e.name.toLowerCase() == clean.toLowerCase()) ?? false;
    if (clash) return FolderResult(false, 'A file called $clean already exists there. Give me another name.');
    return _readBack(FolderOpKind.newSheet, {'folder': parent.path, 'name': clean},
        'Make a blank spreadsheet called "$clean" in ${_where(parent.path)}? Say yes to make it.');
  }

  /// A new text file with the owner's own [words] in it, or empty. An existing file is never replaced.
  Future<FolderResult> prepareNewText(String name, String words, {String inFolder = ''}) async {
    var clean = name.trim();
    if (clean.isEmpty) return const FolderResult(false, 'What should the file be called? Say "create a file called", its name, and "that says" with the words.');
    if (!RegExp(r'\.(?:txt|md)$', caseSensitive: false).hasMatch(clean)) clean = '$clean.txt';
    final parent = await _parent(inFolder);
    if (parent.ask != null) return FolderResult(false, parent.ask!);
    final clash = _last?.entries.any((e) => e.parent == parent.path && e.name.toLowerCase() == clean.toLowerCase()) ?? false;
    if (clash) return FolderResult(false, 'A file called $clean already exists there. Give me another name.');
    final says = words.isEmpty ? 'an empty file' : 'a file';
    return _readBack(FolderOpKind.newText, {'folder': parent.path, 'name': clean, 'words': words},
        'Make $says called "$clean" in ${_where(parent.path)}${words.isEmpty ? '' : ' that says "$words"'}? Say yes to make it.');
  }

  static const _mainNames = {'', 'main', 'the main folder', 'main folder', 'haley folder', 'my haley folder', 'top', 'root'};

  /// Many files at once (rename by a pattern, move, copy, delete, sort by type,
  /// set duplicates aside): one read-back with a count and examples, one yes.
  /// [folder] and [toFolder] are the owner's words, matched to real folders.
  Future<FolderResult> prepareBatch(BatchSpec spec, {String folder = '', String toFolder = ''}) async {
    // A new batch never inherits a previous write approval.
    drop();
    final r = await list();
    if (r.listing == null) return FolderResult(false, r.why!);
    final l = r.listing!;
    if (l.tree == null || l.generation == null) {
      return const FolderResult(false, 'I could not verify the folder for this batch. Nothing was queued.');
    }
    if (!l.writable) {
      return const FolderResult(false, 'Choose a folder for Haley in Permissions first.');
    }
    String? resolve(String spoken, void Function(String) set) {
      if (_mainNames.contains(spoken.trim().toLowerCase())) return null;
      final d = find(l, spoken, directory: true);
      if (d.hit == null) return d.ask;
      set(d.hit!.path);
      return null;
    }

    var from = '', to = '';
    final askFrom = resolve(folder, (p) => from = p);
    if (askFrom != null) return FolderResult(false, askFrom);
    if (spec.op == BatchOp.move || spec.op == BatchOp.copy) {
      if (toFolder.trim().isEmpty) return const FolderResult(false, 'Which folder should they go to?');
      final askTo = resolve(toFolder, (p) => to = p);
      if (askTo != null) return FolderResult(false, askTo);
    }
    if (l.more) {
      return const FolderResult(false, 'Your Haley folder has more files than I can list at once, so I will not change many files blind. Narrow it to one subfolder.');
    }
    final plan = HaleyBatchFiles.plan(l, BatchSpec(spec.op,
        folder: from, match: spec.match, name: spec.name, replace: spec.replace, replaceWith: spec.replaceWith,
        letterCase: spec.letterCase, prefix: spec.prefix, suffix: spec.suffix, toFolder: to));
    if (!plan.ok) return FolderResult(false, plan.spoken);
    final keys = {for (final e in l.entries) e.path: e.writeKey};
    final toCreate = <String>{};
    for (final step in plan.steps) {
      final path = step.args['path'] as String?;
      final dest = (step.args['toFolder'] ?? step.args['folder']) as String?;
      if ((path != null && !_receiptKey(keys[path])) ||
          (dest != null && dest.isNotEmpty && !toCreate.contains(dest) && !_receiptKey(keys[dest]))) {
        return const FolderResult(false, 'I could not identify every file and folder for this batch. Nothing was queued.');
      }
      if (step.method == 'createFolder') {
        final parent = step.args['folder'] as String;
        toCreate.add(parent.isEmpty ? '${step.args['name']}' : '$parent/${step.args['name']}');
      }
    }
    return _readBack(FolderOpKind.batch, const {}, plan.spoken, batch: plan, receipt: l);
  }

  Future<({String path, String? ask})> _parent(String inFolder) async {
    if (_mainNames.contains(inFolder.trim().toLowerCase())) {
      final root = await list(); // fresh names and an approved root before staging
      return (path: '', ask: root.listing == null ? root.why : null);
    }
    final d = await _locate(inFolder, directory: true);
    return (path: d.hit?.path ?? '', ask: d.ask);
  }

  // ------------------------------------------------------------------ confirming

  /// The owner's very next turn after a read-back: yes runs it, no or anything
  /// else drops it (null when nothing was pending or the reply was not for us).
  Future<FolderResult?> ownerReply(String lower, {required bool Function(String) yes, required bool Function(String) no}) async {
    final p = _pending;
    if (p == null) return null;
    _pending = null;
    if (no(lower)) return const FolderResult(true, 'Okay, I left it alone.');
    if (!yes(lower)) return null;
    return _run(p, ConfirmationSource.dedicatedConfirmTurn);
  }

  /// An on-screen tap or a dedicated confirm turn with the read-back's token.
  Future<FolderResult> confirm(String token, ConfirmationSource from) async {
    final p = _pending;
    _pending = null;
    if (p == null || p.token != token) return const FolderResult(false, 'That request expired. Ask again.');
    return _run(p, from);
  }

  void drop() => _pending = null;

  Future<FolderResult> _run(_Pending p, ConfirmationSource from) async {
    if (from != ConfirmationSource.dedicatedConfirmTurn && from != ConfirmationSource.onScreenTap) {
      return const FolderResult(false, 'That needs your own yes.');
    }
    if (_clock().isAfter(p.expires)) return const FolderResult(false, 'That request expired. Ask again.');
    if (p.kind == FolderOpKind.delete && HaleyExperience.locked) {
      return const FolderResult(false, 'Unlock the phone and review the deletion again. Nothing changed.');
    }
    if (p.batch != null) {
      final receipt = p.receipt;
      if (receipt == null) return const FolderResult(false, 'I could not verify this batch. Nothing changed.');
      return _runBatch(p.batch!, receipt, p.expires);
    }
    final (method, args) = switch (p.kind) {
      FolderOpKind.rename => ('renamePath', p.args),
      FolderOpKind.copy => ('copyPath', p.args),
      FolderOpKind.move => ('movePath', p.args),
      FolderOpKind.delete => ('deletePath', p.args),
      FolderOpKind.newFolder => ('createFolder', p.args),
      FolderOpKind.newSheet => (
          'createFile',
          {...p.args, 'mime': xlsxMime, 'bytes': blankWorkbook()},
        ),
      FolderOpKind.newText => (
          'createFile',
          {'folder': p.args['folder'], 'name': p.args['name'], 'mime': 'text/plain', 'bytes': Uint8List.fromList(utf8.encode('${p.args['words']}'))},
        ),
      FolderOpKind.batch => throw StateError('batch runs in _runBatch'),
    };
    // A new document without a folder of its own goes where its subject is kept.
    final makes = method == 'createFile';
    if (makes && '${args['folder'] ?? ''}'.isEmpty) args['folder'] = await HaleyFiling.documentFolder('${args['name']}');
    final reviewed = p.kind == FolderOpKind.rename ||
        p.kind == FolderOpKind.copy || p.kind == FolderOpKind.move ||
        p.kind == FolderOpKind.delete;
    final receipt = p.receipt;
    if (reviewed && receipt == null) return _unverifiedSelection;
    String? code;
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        reviewed ? 'applyBatchStep' : method,
        reviewed ? {...args, 'op': method, 'expectTree': receipt!.tree,
          'expectGeneration': receipt.generation} : args,
      );
      code = raw?['status'] as String?;
    } on PlatformException {
      code = 'FAILED';
    } on MissingPluginException {
      code = 'NOT_IN_BUILD';
    }
    _last = null;
    if (makes && code == 'OK') await HaleyFiling.documentSaved('${args['folder'] ?? ''}', '${args['name']}');
    final path = '${p.args['path'] ?? p.args['name']}';
    final dest = _where('${p.args['toFolder'] ?? args['folder'] ?? ''}');
    final ok = switch (p.kind) {
      FolderOpKind.batch => '',
      FolderOpKind.rename => 'Renamed to ${p.args['to']}.',
      FolderOpKind.copy => 'Copied $path to $dest.',
      FolderOpKind.move => 'Moved $path to $dest.',
      FolderOpKind.delete => 'Deleted $path.',
      FolderOpKind.newFolder => 'Made the folder ${p.args['name']} in $dest.',
      FolderOpKind.newText => 'Made ${p.args['name']} in $dest.',
      FolderOpKind.newSheet => 'Made the blank spreadsheet ${p.args['name']} in $dest. Say open ${p.args['name']} to start on it.',
    };
    return FolderResult(code == 'OK', code == 'OK' ? ok : _why(code, path));
  }

  static bool _receiptKey(String? key) => key != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(key);

  /// The reviewed tree and each source/destination are checked again natively.
  Future<FolderResult> _runBatch(BatchPlan plan, FolderListing receipt, DateTime expiry) async {
    var done = 0, created = 0;
    final keys = {for (final e in receipt.entries) e.path: e.writeKey};
    String? stop;
    for (final s in plan.steps) {
      if (_clock().isAfter(expiry)) { stop = 'The confirmation expired.'; break; }
      String? code;
      String? folderKey;
      final path = s.args['path'] as String?;
      final dest = (s.args['toFolder'] ?? s.args['folder']) as String?;
      try {
        final raw = await _channel.invokeMapMethod<String, Object?>('applyBatchStep', {
          ...s.args, 'op': s.method, 'expectTree': receipt.tree, 'expectGeneration': receipt.generation,
          if (path != null) 'sourceKey': keys[path],
          if (dest != null && dest.isNotEmpty) 'destKey': keys[dest],
        });
        code = raw?['status'] as String?;
        folderKey = raw?['folderKey'] as String?;
      } on PlatformException {
        code = 'FAILED';
      } on MissingPluginException {
        code = 'NOT_IN_BUILD';
      }
      if (s.method == 'createFolder') {
        if (code == 'OK') {
          created++;
          final parent = s.args['folder'] as String;
          keys[parent.isEmpty ? '${s.args['name']}' : '$parent/${s.args['name']}'] = folderKey;
          if (_receiptKey(folderKey)) continue;
          stop = 'I made the ${s.from} folder, but could not verify it for the batch.';
          break;
        }
      } else if (code == 'OK') {
        done++;
        continue;
      }
      if (code == 'COPIED_NOT_REMOVED') {
        _last = null;
        final remaining = plan.files - done - 1;
        return FolderResult(false, 'Completed $done of ${plan.files}. ${s.from}: ${_why(code, s.from)} '
            'I stopped with $remaining remaining.');
      }
      stop = s.method == 'createFolder' ? 'I could not make the ${s.from} folder.' : '${s.from}: ${_why(code, s.from)}';
      break;
    }
    _last = null;
    if (stop != null && created > 0 && done == 0) {
      return FolderResult(false, '$stop I made $created ${created == 1 ? 'folder' : 'folders'}, but no files were changed.');
    }
    return FolderResult(stop == null, HaleyBatchFiles.finished(plan.op!, done, plan.files, stop));
  }

  static String _why(String? code, String path) {
    return switch (code) {
      'NAME_TAKEN' => 'Something with that name is already there, so I changed nothing.',
      'NOT_FOUND' => 'I could not find $path any more.',
      'FOLDER_NOT_FOUND' => 'That folder is not there any more.',
      'FOLDER_CHANGED' || 'STALE_SELECTION' => 'The reviewed file or folder changed. Ask again.',
      'SAME_FOLDER' => 'It is already in that folder.',
      'IS_FOLDER' => 'I can copy or move single files, not whole folders.',
      'NOT_EMPTY' => 'That folder is not empty, so I left it. Delete or move what is inside first.',
      'BAD_NAME' => 'That name is not allowed. Avoid slashes and symbols.',
      'NAME_CHANGED' => 'Your folder would not keep that exact name, so I removed what I made and changed nothing.',
      'COPIED_NOT_REMOVED' => 'I copied it, but the original could not be removed, so it is now in both places.',
      'WRITE_FAILED' => 'Writing failed, so I removed the incomplete copy. Nothing changed.',
      'NOT_SUPPORTED' => 'That folder does not allow this.',
      'LOCKED' => 'Unlock the phone first.',
      'FOLDER_REQUIRED' || 'REVOKED' => 'Choose a folder for Haley in Permissions first.',
      'NOT_IN_BUILD' => 'Folder operations are not in this build.',
      _ => 'That did not work, and nothing was changed.',
    };
  }

  // ------------------------------------------------------------------ blank workbook

  static const xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

  /// A minimal valid XLSX (one empty sheet named Sheet1), built here so no
  /// template file has to ship. Stored (uncompressed) ZIP entries.
  static Uint8List blankWorkbook() {
    const ct = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>';
    const rels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>';
    const workbook = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>';
    const workbookRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '</Relationships>';
    const sheet = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData/></worksheet>';
    return storedZip({
      '[Content_Types].xml': ct,
      '_rels/.rels': rels,
      'xl/workbook.xml': workbook,
      'xl/_rels/workbook.xml.rels': workbookRels,
      'xl/worksheets/sheet1.xml': sheet,
    });
  }

  static Uint8List storedZip(Map<String, String> files) {
    final out = BytesBuilder();
    final central = BytesBuilder();
    void u16(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF]);
    void u32(BytesBuilder b, int v) => b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
    for (final e in files.entries) {
      final name = utf8.encode(e.key), data = utf8.encode(e.value);
      final crc = _crc32(data), offset = out.length;
      void header(BytesBuilder b, bool local) {
        u32(b, local ? 0x04034b50 : 0x02014b50);
        if (!local) u16(b, 20); // made by
        u16(b, 20); // version needed
        u16(b, 0x0800); // UTF-8 names
        u16(b, 0); // stored
        u16(b, 0); // time
        u16(b, 0x21); // date: 1980-01-01
        u32(b, crc);
        u32(b, data.length);
        u32(b, data.length);
        u16(b, name.length);
        u16(b, 0); // extra
        if (!local) {
          u16(b, 0); // comment
          u16(b, 0); // disk
          u16(b, 0); // internal attributes
          u32(b, 0); // external attributes
          u32(b, offset);
        }
        b.add(name);
      }

      header(out, true);
      out.add(data);
      header(central, false);
    }
    final cdOffset = out.length, cd = central.toBytes();
    out.add(cd);
    u32(out, 0x06054b50);
    u16(out, 0);
    u16(out, 0);
    u16(out, files.length);
    u16(out, files.length);
    u32(out, cd.length);
    u32(out, cdOffset);
    u16(out, 0);
    return out.toBytes();
  }

  static final List<int> _table = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    return c;
  });

  static int _crc32(List<int> bytes) {
    var c = 0xFFFFFFFF;
    for (final b in bytes) {
      c = _table[(c ^ b) & 0xFF] ^ (c >>> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }
}
