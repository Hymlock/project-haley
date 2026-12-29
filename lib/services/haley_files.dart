import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_job_queue.dart';
import 'haley_run.dart';
import 'haley_document_tools.dart' show HaleyDocumentTools;
import 'haley_library.dart';
import 'haley_storage.dart';

/// Paths are relative to the primary shared volume. A destination is the full new path.
class HaleyFiles {
  HaleyFiles({MethodChannel? channel})
    : channel = channel ?? const MethodChannel('haley/files');
  final MethodChannel channel;
  static final instance = HaleyFiles();
  static const privatePlace = '@private';
  static const home = 'Documents/Haley';
  static const trash = '$home/.trash';

  /// The places the Files screen and a spoken request know, with the owner's folder as it is now.
  static Map<String, String> get shortcuts {
    final lib = haleyLibraryVoice.lib;
    return {
      "Haley's private files": privatePlace,
      'Library': lib.base,
      'Downloads': 'Download',
      'Documents': 'Documents',
      'DCIM': 'DCIM',
      for (final k in LibraryKind.values)
        if (k != LibraryKind.documents) HaleyLibrary.names[k]!: lib.placeNow(k),
      'Trash': trash,
    };
  }

  static const reads = {'list', 'stat', 'storage', 'search', 'archive'};
  static const writes = {
    'copy',
    'move',
    'rename',
    'mkdir',
    'trash',
    'restore',
    'deleteForever',
    'zip',
    'unzip',
    'share',
    'open',
  };
  static const privateLookupOps = {'list', 'stat', 'search', 'archive', 'openPicker'};
  static const queued = {
    'copy',
    'zip',
    'unzip',
    'search',
    'storage',
    'deleteForever',
    'archive',
  };
  static String child(String parent, String name) =>
      parent.isEmpty ? name : '$parent/$name';
  static String parent(String path) =>
      path.split('/').take(path.split('/').length - 1).join('/');

  /// What [execute] answers for "open" or "share" when no app on the phone takes the file.
  static const noApp = 'No app can open this';

  /// What [execute] answers for "open" when the one app (or the default app) for the file opened it.
  static const openedInApp = 'Opened in its app';

  /// What [execute] answers when Android shows its list of apps: nothing is open yet.
  static const chooser = 'Requested Android chooser';

  /// What to say while Android's list of apps for [name] shows (emulator, Dec 29: "Opened" over the list).
  static String chooseSays(String name) => 'More than one app on this phone can open $name. Choose one in Android\'s list.';

  /// What to say when no app can open or take [name]; Haley's own code view does not open shared files yet.
  static String noAppSays(String name, {bool share = false}) => share
      ? 'No app on this phone can take $name, so nothing opened.'
      : 'No app on this phone can open $name, so nothing opened. Install an app that opens this kind of file, then ask again.';

  Future<Object?> execute(
    String op,
    String path, {
    String? to,
    String? query,
    String? extension,
    bool contents = false,
    bool includeNames = false,
    bool confirmed = false,
    bool choose = false,
  }) async {
    if (!reads.contains(op) && !writes.contains(op)) {
      throw ArgumentError.value(op);
    }
    if (writes.contains(op) && !confirmed) {
      throw StateError('Confirm $op for $path first.');
    }
    final args = <String, Object?>{
      'path': path,
      'to': ?to,
      'query': ?query,
      'extension': ?extension,
      if (contents) 'contents': true,
      if (contents && includeNames) 'includeNames': true,
      if (op == 'deleteForever' && confirmed) 'ownerConfirmed': true,
      if (choose) 'choose': true,
    };
    final Object? result;
    try {
      result = queued.contains(op)
          ? await _job(op, args)
          : await channel.invokeMethod<Object?>(op, args);
    } on PlatformException catch (e) {
      if (op != 'list' || (e.code != 'files' && e.code != 'missing')) rethrow;
      return _listFailed(path, e);
    }
    if (op == 'trash' && result is String) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('files.lastTrash', result);
      // What each trash ticket holds, so "restore report.pdf" finds it by name.
      final list = [
        ...await trashed(),
        {
          'ticket': result,
          'origin': path,
          'at': DateTime.now().millisecondsSinceEpoch,
        },
      ];
      await prefs.setString(
        'files.trashed',
        jsonEncode(list.length > 100 ? list.sublist(list.length - 100) : list),
      );
    }
    if (op == 'restore' || op == 'deleteForever') {
      final prefs = await SharedPreferences.getInstance();
      if (op == 'deleteForever' && await lastTrash() == path) await prefs.remove('files.lastTrash');
      await prefs.setString(
        'files.trashed',
        jsonEncode(
          [...await trashed()]..removeWhere((t) => t['ticket'] == path),
        ),
      );
    }
    return result;
  }

  Future<String> exportFiles(
    Future<String> Function(String, Future<void> Function(int, int)) work,
  ) async =>
      await _job('Export', {'path': 'Haley files'}, batch: work) as String;

  Future<Object?> _job(
    String op,
    Map<String, Object?> args, {
    Future<String> Function(String, Future<void> Function(int, int))? batch,
  }) async {
    final queue = await HaleyJobQueue.shared();
    if (queue == null) {
      // Why is in the log (the step and the kind of error); what she says stays plain.
      throw StateError(HaleyJobQueue.unavailableLine);
    }
    final id = HaleyJobQueue.newId('f');
    final title = privateLookupOps.contains(op) ? 'Private file lookup' : '$op ${args['path']}';
    await queue.submit(id: id, kind: 'files', title: title, resource: 'files');
    final runs = HaleyRuns.instance;
    await runs.load(quiet: true);
    final active = Zone.current[HaleyDocumentTools.turnKey];
    final parent = runs.runs.where((r) => r.steps.contains(active)).firstOrNull;
    final run = parent ?? runs.begin(title, [title]);
    final step = parent != null && active is RunStep
        ? active
        : run.steps.single;
    step.job = id;
    step.onCancel = () {
      unawaited(queue.cancel(id));
      return true;
    };
    step.onStop = () async {
      await queue.cancel(id);
    };
    run.touch();
    Timer? timer;
    var polling = false;
    var stopped = false;
    try {
      final row = await queue.waitTurn(
        id,
        onWait: (row) {
          step.line = row.ahead;
          run.touch();
        },
      );
      if (row?.state != JobState.running) {
        throw StateError('File job did not start.');
      }
      step.state = RunState.running;
      run.touch();
      timer = Timer.periodic(const Duration(seconds: 1), (_) async {
        if (polling) return;
        polling = true;
        try {
          if ((await queue.heartbeat()).contains(id)) {
            stopped = true;
            await channel.invokeMethod<void>('cancel', {'job': id});
          } else {
            if (batch != null) return;
            final n = await channel.invokeMethod<int>('progress', {'job': id});
            if (n != null) {
              final stage = '$op · ${HaleyLibrary.size(n)} processed';
              await queue.reportProgress(id, JobProgress(n, 0, stage));
              step
                ..hasProgress = true
                ..done = n
                ..stage = stage;
              run.touch();
            }
          }
        } on Exception {
          /* The native completion remains authoritative. */
        } finally {
          polling = false;
        }
      });
      Future<void> progress(int done, int total) async {
        if (stopped ||
            run.cancelled ||
            (await queue.heartbeat()).contains(id)) {
          throw PlatformException(
            code: 'cancelled',
            message: 'Export stopped after $done items.',
          );
        }
        final stage = 'Processed $done of $total items';
        await queue.reportProgress(id, JobProgress(done, total, stage));
        step
          ..hasProgress = true
          ..done = done
          ..total = total
          ..stage = stage;
        run.touch();
      }

      final result = batch == null
          ? await channel.invokeMethod<Object?>(op, {...args, 'job': id})
          : await batch(id, progress);
      if (batch != null) step.note = '$result';
      await queue.finish(
        id,
        JobState.done,
        note: batch == null ? title : '$result',
      );
      if (parent == null) step.state = RunState.done;
      return result;
    } catch (e) {
      final note = privateLookupOps.contains(op) ? 'Private file lookup did not finish.' : e.toString();
      if (parent == null) {
        step.state = e is PlatformException && e.code == 'cancelled'
            ? RunState.cancelled
            : RunState.failed;
        step.note = note;
      }
      await queue.finish(
        id,
        e is PlatformException && e.code == 'cancelled'
            ? JobState.stopped
            : JobState.failed,
        note: note,
      );
      rethrow;
    } finally {
      timer?.cancel();
      if (parent == null) step.endedAt = DateTime.now();
      step.onStop = null;
      step.onCancel = null;
      run.touch();
      await queue.releaseMaker(id);
    }
  }

  /// A folder that could not be listed. Haley's own folders (under [home]) that are not there
  /// yet, as on a fresh install before anything was saved, are made and shown empty; any other
  /// missing folder, or one that cannot be read, is a [HaleyFilesProblem] in plain words.
  /// A listing that failed: only a folder the phone says is not there is "missing". Haley's own
  /// folders are then made, level by level, and listed afresh; anything else is said plainly,
  /// never shown as an empty folder.
  Future<List<Object?>> _listFailed(String path, PlatformException e) async {
    final shown = _shown(path);
    if (e.code != 'missing') throw HaleyFilesProblem("Files couldn't read $shown. Try again, or go up a folder.");
    if (path != home && !path.startsWith('$home/')) {
      throw HaleyFilesProblem("$shown isn't on the phone. It may have been moved or deleted.");
    }
    final parts = path.split('/');
    for (var i = 2; i <= parts.length; i++) {
      try {
        await channel.invokeMethod<Object?>('mkdir', {'path': parts.take(i).join('/')});
      } on PlatformException catch (made) {
        if (made.code == 'exists') continue;
        throw HaleyFilesProblem(
            "Haley couldn't make her $shown folder, so there is nothing to show yet. Check Files access for Haley in Settings, then try again.");
      }
    }
    try {
      final again = await channel.invokeMethod<Object?>('list', {'path': path});
      return again is List ? again : const [];
    } on PlatformException {
      throw HaleyFilesProblem("Files couldn't read $shown. Try again, or go up a folder.");
    }
  }

  static String _shown(String path) => path.isEmpty ? 'this folder' : path.split('/').last;

  Future<List<Map<String, Object?>>> entries(String path) async => [
    for (final item in (await execute('list', path)) as List)
      Map<String, Object?>.from(item as Map),
  ];

  /// Trash tickets Haley made, oldest first: {ticket, origin, at}.
  static Future<List<Map<String, Object?>>> trashed() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      return [
        for (final t
            in jsonDecode(prefs.getString('files.trashed') ?? '[]') as List)
          Map<String, Object?>.from(t as Map),
      ];
    } on Object {
      return [];
    }
  }

  static Future<String?> lastTrash() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getString('files.lastTrash');
  }
}

/// A Files problem already put in words for the person; never a raw channel error.
class HaleyFilesProblem implements Exception {
  const HaleyFilesProblem(this.message);
  final String message;
  @override
  String toString() => message;
}
