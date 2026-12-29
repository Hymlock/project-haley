import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'haley_backup.dart';
import 'haley_files.dart';
import 'haley_filing.dart';
import 'haley_library.dart';
import 'haley_sealed_prefs.dart';
import 'haley_wake_training.dart';
import 'memory_backend.dart';
import 'memory_backend_channel.dart';
import 'owner_memory.dart' show OwnerMemory;

typedef WakeClip = ({String name, DateTime date, Future<Uint8List?> Function() load});
typedef ExportRow = ({Made item, String title});

class HaleyExports {
  HaleyExports(this.filing, {this.documents = getApplicationDocumentsDirectory});
  final Future<Directory> Function() documents;
  static final _instance = HaleyExports(HaleyFiling.instance);
  static HaleyExports get instance => instanceForTest ?? _instance;

  @visibleForTesting
  static HaleyExports? instanceForTest;
  static Future<List<WakeClip>> Function()? wakeClips = HaleyWakeTraining.clips;
  final HaleyFiling filing;
  HaleyLibrary get lib => filing.lib;
  String get root => lib.storageRoot.path;
  /// What the personal export copies, in the order it says them.
  static const personalGroups = [
    'Memories', 'Conversation history', 'Notes and knowledge', 'Personal notes', 'To-dos',
    'Calendar reminders', 'Task history', 'Studio history', 'Wake recordings',
  ];

  /// The question before a personal export: every group it copies, where, and that the copies
  /// are readable (B26). [only] limits it, as for "export my memories".
  static String warningFor([Set<String>? only]) {
    final groups = [for (final g in personalGroups) if (only == null || only.contains(g)) g.toLowerCase()];
    final what = groups.length == 1 ? groups.single : '${groups.take(groups.length - 1).join(', ')} and ${groups.last}';
    return 'This copies your $what out as readable files, into ${personalFolder()}. '
        'Anyone with access to that folder can read them. Passwords, keys, tokens and sign-ins are left out. '
        'This is not your encrypted backup. Export personal data?';
  }

  static String get warning => warningFor();

  /// Said when the personal export's folder is not the one the owner approved: nothing copied.
  static const folderMoved = 'The export folder changed after you said yes, so I copied nothing. Ask again to export to the new folder.';

  /// Where today's personal export goes: the owner's own Files folder, as the export writes it.
  static String personalFolder() {
    final day = DateTime.now().toIso8601String().split('T').first;
    String base;
    try {
      base = instance.lib.base;
    } catch (_) {
      base = 'Haley';
    }
    return '$base/${HaleyLibrary.exports}/$day/Personal data';
  }

  Future<void> unlock() async {
    final status = await filing.channel.invokeMapMethod<String, Object?>(
      'access',
    );
    if (status?['locked'] != false)
      throw PlatformException(
        code: 'LOCKED',
        message: 'Unlock the phone to use private files.',
      );
  }

  Future<List<ExportRow>> catalog(List<String> failed) async {
    await unlock();
    await lib.settle?.call(lib);
    final rows = <ExportRow>[];
    for (final source in filing.sources.entries) {
      await unlock();
      try {
        for (final m in await source.value()) {
          final title = await lib.readableName(
            m.kind,
            m.ext,
            name: m.name,
            prompt: m.prompt,
          );
          rows.add((item: m, title: title));
        }
      } catch (_) {
        failed.add(source.key);
      }
    }
    await unlock();
    rows.sort(
      (a, b) => (b.item.at?.millisecondsSinceEpoch ?? 0).compareTo(
        a.item.at?.millisecondsSinceEpoch ?? 0,
      ),
    );
    return rows;
  }

  /// Find the tracked shared Code folder, including when the owner moved it.
  Future<String> sharedCodeFolder() async {
    await unlock();
    await lib.look();
    await unlock();
    return lib.placeNow(LibraryKind.code);
  }

  // Never include common private key, local credential/config or Git storage
  // files in a bulk code copy. This isn't content inspection of arbitrary files.
  static bool codeMayExport(String relative) {
    final secret = RegExp(
      r'^(?:\.haley-meta|\.git|\.ssh|\.gnupg|\.env(?:\..+)?|\.netrc|\.npmrc|\.pypirc|\.git-credentials|id_(?:rsa|dsa|ecdsa|ed25519)(?:\..+)?|(?:service[-_]?account|credentials?|passwords?|secrets?)(?:\..+)?)$|[.](?:pem|key|pfx|p12|jks|kdbx|keystore)$',
      caseSensitive: false,
    );
    return relative.split('/').every((part) =>
        part.isNotEmpty && part != '.' && part != '..' && !part.contains('\\') &&
        !part.contains(':') && !secret.hasMatch(part));
  }

  // Revalidate old file paths at copy time; a stale catalog can neither move
  // the original nor copy an unrelated path or a link out of storage.
  Future<String> _earlierPath(File source) async {
    String slash(String value) => value.replaceAll('\\', '/');
    final absolute = slash(source.absolute.path);
    final parent = slash(lib.storageRoot.absolute.path).replaceFirst(RegExp(r'/+$'), '');
    if (!absolute.startsWith('$parent/')) throw StateError('File is not in shared storage.');
    final relative = absolute.substring(parent.length + 1);
    final parts = relative.split('/');
    if (parts.length < 2 || !codeMayExport(relative) ||
        !HaleyLibrary.before.contains(parts.take(parts.length - 1).join('/'))) {
      throw StateError('This file is not an exportable earlier output.');
    }
    final resolved = slash(await source.resolveSymbolicLinks());
    final resolvedRoot = slash(await lib.storageRoot.resolveSymbolicLinks()).replaceFirst(RegExp(r'/+$'), '');
    if (resolved != '$resolvedRoot/$relative' || !await source.exists()) {
      throw StateError('The earlier output is no longer at that location.');
    }
    return relative;
  }

  Future<String> copy(ExportRow row, String folder, {String? job}) async {
    await unlock();
    if (folder
        .split('/')
        .any((s) => s.isEmpty || s == '.' || s == '..' || s.contains('\\'))) {
      throw const FormatException('Choose a folder in shared storage.');
    }
    if (!RegExp(
      r'^[a-zA-Z0-9]+$',
    ).hasMatch(row.item.ext.replaceFirst(RegExp(r'^\.'), ''))) {
      throw const FormatException('Unknown file type.');
    }
    final dir = Directory('$root/$folder');
    await dir.create(recursive: true);
    final m = row.item;
    final name = await lib.readableName(
      m.kind,
      m.ext,
      name: m.name,
      prompt: m.prompt,
      folder: dir.path,
    );
    final path = '$folder/$name';
    final args = <String, Object?>{'path': path, 'job': ?job};
    if (m.move case final source?) {
      final relative = await _earlierPath(source);
      await unlock();
      await filing.channel.invokeMethod<Object?>('copy', {
        'path': relative, 'to': path, 'job': ?job,
      });
    } else if (m.from != null) {
      await filing.channel.invokeMethod<Object?>('copyIn', {
        ...args,
        'from': m.from,
        'at': m.at?.millisecondsSinceEpoch,
      });
    } else {
      final bytes = await m.bytes?.call();
      if (bytes == null) throw StateError('Missing file');
      await unlock();
      await filing.channel.invokeMethod<void>('writeNew', {
        ...args,
        'bytes': bytes,
      });
    }
    return path;
  }

  static const labels = {
    'jarvis_memory_history_v1': 'Conversation history',
    'jarvis_notes_knowledge_v1': 'Notes and knowledge',
    'jarvis_todos_v1': 'To-dos',
    'jarvis_calendar_items_v1': 'Calendar reminders',
    'hermes_user_md_v2': 'Personal notes',
    'task_history_v1': 'Task history',
    'haley.studio.history.v1': 'Studio history',
  };

  static final sensitive = RegExp(
    r'password|passwd|key|token|login|sign.?in|auth|bearer|passcode|secret|credential|cookie',
    caseSensitive: false,
  );
  /// A secret written out in the owner's own words: the sentence with it goes, the rest of the note stays.
  static final _told = RegExp(
    r'[^.!?\n]*\b(?:password|passwd|passcode|api.?key|private.?key|bearer|'
    r'(?:token|login|log.?in|sign.?in|authorization|secret|credentials?|cookie)(?=\s*(?:[:=]|is\b|are\b)))\b[^\n]*',
    caseSensitive: false,
  );
  static Object? clean(Object? value) {
    if (value is Map)
      return {
        for (final e in value.entries)
          if (!HaleyBackup.isSecretKey(e.key.toString()) &&
              !sensitive.hasMatch(e.key.toString()))
            e.key: clean(e.value),
      };
    if (value is List) return value.map(clean).toList();
    return value is String ? value.replaceAll(_told, '[private]') : value;
  }

  Future<List<ExportRow>> _personal(List<String> failed, [Set<String>? only]) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final rows = <ExportRow>[];
    void add(String label, String raw) {
      Object? data;
      try {
        data = jsonDecode(raw);
      } on FormatException {
        data = raw;
      }
      final bytes = utf8.encode(
        const JsonEncoder.withIndent('  ').convert(clean(data)),
      );
      rows.add((
        title: label,
        item: Made(
          label,
          LibraryKind.documents,
          'json',
          name: label,
          bytes: () async => bytes,
        ),
      ));
    }

    for (final entry in labels.entries) {
      await unlock();
      if (only != null && !only.contains(entry.value)) continue;
      if (!prefs.containsKey(entry.key)) continue;
      final raw = await HaleySealedPrefs.read(prefs, entry.key);
      if (raw == null) {
        failed.add(entry.value);
      } else {
        add(entry.value, raw);
      }
    }
    await unlock();
    if (only == null || only.contains('Memories')) try {
      final mem = await ChannelMemoryBackend().load();
      if (mem.status == BackendStatus.ok && mem.payload != null) {
        final copy = OwnerMemory.transferableSnapshot(mem.payload!);
        if (copy == null) {
          failed.add('Memories');
        } else {
          add('Memories', copy);
        }
      } else if (mem.status != BackendStatus.empty) {
        failed.add('Memories');
      }
    } catch (_) {
      failed.add('Memories');
    }
    final clips = wakeClips;
    if (clips != null && (only == null || only.contains('Wake recordings'))) {
      await unlock();
      try {
        for (final clip in await clips()) {
          rows.add((
            title: clip.name,
            item: Made(
              clip.name,
              LibraryKind.recordings,
              'wav',
              name: clip.name,
              at: clip.date,
              bytes: clip.load,
            ),
          ));
        }
      } catch (_) {
        failed.add('Wake recordings');
      }
    }
    return rows;
  }

  // These are already visible under Documents. Keep them out of the private
  // catalog and the personal-data consent flow.
  Future<void> addFiledDocuments(List<ExportRow> rows, List<String> failed) async {
    // Direct library saves have no pending outbox item. Export only a
    // labeled document whose bytes still match, never a neighboring file.
    try {
      await unlock();
      for (final i in await lib.items(LibraryKind.documents)) {
        final meta = i.meta;
        final ext = i.name.split('.').last.toLowerCase();
        if (meta['id'] != null || meta['sha'] is! String ||
            meta['kind'] != LibraryKind.documents.name || meta['bytes'] != i.bytes ||
            !(ext == 'pptx' || (ext == 'csv' && meta['source'] == 'sensor record'))) continue;
        rows.add((title:i.name, item:Made('document:${meta['sha']}', i.kind, ext,
          name:i.name.substring(0,i.name.length-ext.length-1), at:i.modified,
          bytes: () async {
            await unlock();
            final path = await i.file.resolveSymbolicLinks();
            if (path.replaceAll('\\','/') != i.file.absolute.path.replaceAll('\\','/') ||
                await i.file.length() != i.bytes) return null;
            final data = await i.file.readAsBytes();
            return HaleyLibrary.shaOf(data) == meta['sha'] ? data : null;
          })));
      }
    } on PlatformException {
      rethrow;
    } on Object {
      failed.add('Saved documents');
    }
  }

  /// [only] limits a personal export to those [personalGroups] ("export my memories").
  /// [approvedFolder] is the folder the owner heard and said yes to; when it is given, or when
  /// [confirmPersonal] shows the question here, nothing is written if the folder is another by
  /// the time the copies start (a moved Files folder, or midnight passing).
  Future<String> export({Future<bool> Function()? confirmPersonal, Set<String>? only, String? approvedFolder}) async {
    try {
      await unlock();
      // The question names the folder: settle first so it is the one the copies go to.
      if (confirmPersonal != null) await lib.settle?.call(lib);
      final shown = confirmPersonal == null ? null : approvedFolder ?? personalFolder();
      if (confirmPersonal != null && !await confirmPersonal())
        return 'Personal data stayed private.';
      await unlock();
      return await HaleyFiles.instance.exportFiles((job, progress) async {
        await unlock();
        await lib.settle?.call(lib);
        final failed = <String>[];
        final personal = confirmPersonal != null;
        if (personal && personalFolder() != shown) return folderMoved;
        final rows = personal ? await _personal(failed, only) : await catalog(failed);
        if (!personal) await addFiledDocuments(rows, failed);
        final day = DateTime.now().toIso8601String().split('T').first;
        // A personal export goes exactly where the owner said yes, even if midnight passes now.
        final base = personal ? shown!.substring(0, shown.length - '/Personal data'.length) : '${lib.base}/${HaleyLibrary.exports}/$day';
        var code = lib.place(LibraryKind.code);
        final projects = <({String path, bool local})>[];
        Future<void> collect(Directory dir, bool local) async {
          if (!await dir.exists()) return;
          if (await FileSystemEntity.isLink(dir.path)) throw StateError('Linked code folder');
          await for (final file in dir.list(recursive: true, followLinks: false)) {
            if (file is! File) continue;
            final relative = file.path.substring(dir.path.length+1).replaceAll('\\', '/');
            if (!codeMayExport(relative)) continue;
            projects.add((path: relative, local: local));
          }
        }
        if (!personal) {
          try {
            code = await sharedCodeFolder();
            if (lib.base == code || lib.base.startsWith('$code/')) throw StateError('Export inside Code');
            await collect(Directory('$root/$code'), false);
          } catch (_) { failed.add('Shared code'); }
          try {
            final docs = await documents();
            await collect(Directory(docs.path + '/Code'), true);
          } catch (_) { failed.add('Private code'); }
        }
        final mixed = projects.any((e) => e.local) && projects.any((e) => !e.local);
        var codeFolder = 'Code';
        for (
          var n = 2;
          projects.isNotEmpty &&
              await Directory('$root/$base/$codeFolder').exists();
          n++
        ) {
          codeFolder = 'Code ($n)';
        }
        var copied = 0;
        final total = rows.length + projects.length;
        for (var i = 0; i < total; i++) {
          await progress(i, total);
          await unlock();
          var title = 'Code';
          try {
            if (i < rows.length) {
              final row = rows[i];
              title = row.title;
              final group = personal
                  ? 'Personal data'
                  : HaleyLibrary.names[row.item.kind]!;
              await copy(row, '$base/$group', job: job);
            } else {
              final file = projects[i - rows.length];
              title = file.path;
              final prefix = mixed ? (file.local ? 'Private/' : 'Shared/') : '';
              final dest = '$base/$codeFolder/$prefix$title';
              await File('$root/$dest').parent.create(recursive: true);
              await unlock();
              await filing.channel.invokeMethod<Object?>(file.local ? 'copyIn' : 'copy', {
                'job': job,
                if (file.local) ...{'from': 'code:$title', 'path': dest}
                else ...{'path': '$code/$title', 'to': dest},
              });
            }
            copied++;
          } catch (e) {
            if (e is PlatformException &&
                (e.code == 'cancelled' || e.code == 'LOCKED'))
              rethrow;
            failed.add(title);
          }
        }
        await unlock();
        await progress(total, total);
        return 'Copied $copied files to $base.${failed.isEmpty ? '' : ' Could not copy ${failed.join(', ')}.'}';
      });
    } on PlatformException catch (e) {
      return e.message ?? 'Export stopped.';
    } catch (_) {
      return 'Export stopped. Check storage access and available space.';
    }
  }
}

