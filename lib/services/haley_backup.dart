// One-tap backup and restore of Haley's workflows, memory and settings.
//
// Everything is gathered here as text, then sealed natively with the owner's
// passphrase (haley/backup: PBKDF2 + AES-256-GCM) into a .haleybackup file in
// Haley's own storage; sharing it anywhere is a separate tap. Restoring opens
// the file, shows the owner what is inside, and replaces only the parts they
// pick. Keys that look like tokens, passwords or API keys are never written to
// a backup, and the passphrase is never stored.
import 'haley_experience.dart';
import 'haley_owner_check.dart';
import 'haley_sealed_prefs.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'memory_backend.dart';
import 'owner_memory.dart';
import 'memory_backend_channel.dart';

Future<String?> _prepareRestoredMemory((String, String?) snapshot) =>
    OwnerMemory.carryErasures(snapshot.$1, snapshot.$2);

enum BackupPart { workflows, memory, settings }

extension BackupPartText on BackupPart {
  String get title => switch (this) {
        BackupPart.workflows => 'Workflows',
        BackupPart.memory => 'Memory',
        BackupPart.settings => 'Settings',
      };
  String get file => '$name.json';
}

final class BackupFile {
  const BackupFile(this.path, this.name, this.size, this.modified, {this.own = true});
  final String path, name;
  final int size;
  final DateTime modified;

  /// In Haley's own backup folder (false: found in Download).
  final bool own;
}

/// What an opened backup holds, shown to the owner before anything is replaced.
final class BackupContents {
  BackupContents(this.parts, this.created, {this.memoryRevision});
  final (int, String)? memoryRevision;

  // Version alone can repeat after reset. Retain only the opaque native stamp
  // from the reviewed store, not any of its plaintext.
  static (int, String)? revision(BackendSnapshot snapshot) {
    final stamp = snapshot.stamp;
    if (stamp == null || (snapshot.status != BackendStatus.empty && snapshot.status != BackendStatus.ok)) return null;
    return (snapshot.version, stamp);
  }
  final Map<BackupPart, String> parts;
  final DateTime? created;

  int count(BackupPart p) {
    final raw = parts[p];
    if (raw == null) return 0;
    try {
      final v = jsonDecode(raw);
      if (p == BackupPart.memory) {
        final m = v is Map ? v['payload'] : null;
        if (m is! String) return 0;
        final d = jsonDecode(m);
        return d is Map && d['entries'] is List ? (d['entries'] as List).length : (d is Map ? d.length : 1);
      }
      return v is Map ? v.length : 0;
    } on FormatException {
      return 0;
    }
  }
}

final class HaleyBackup {
  HaleyBackup({MethodChannel? channel, Future<SharedPreferences> Function()? prefs, MemoryBackend? memory, DateTime Function()? clock,
      HaleyExperience? experience})
      : _experience = experience ?? (prefs == null ? HaleyExperience.instance : HaleyExperience(prefs: prefs)),
        _channel = channel ?? const MethodChannel('haley/backup'),
        _prefs = prefs ?? SharedPreferences.getInstance,
        _memory = memory ?? ChannelMemoryBackend(),
        _clock = clock ?? DateTime.now;

  static final instance = HaleyBackup();
  static const minPassphrase = 8;

  final MethodChannel _channel;
  final HaleyExperience _experience;
  final Future<SharedPreferences> Function() _prefs;
  final MemoryBackend _memory;
  final DateTime Function() _clock;

  static final _secret = RegExp(r'token|secret|password|passwd|api[_.-]?key|apikey|credential|oauth|session[_.-]?id|cookie|private[_.-]?key',
      caseSensitive: false);
  static final _workflow = RegExp(r'pipeline|workflow|studio|routine|macro', caseSensitive: false);

  /// Never backed up (and never overwritten on restore).
  static bool isSecretKey(String key) => key != 'ai_max_tokens' && _secret.hasMatch(key);
  /// Learning-layer state that never goes into a backup (plan v3 R1-4): the older remembered
  /// meanings (moved into the learning layer as suggestions).
  /// Owner checks and device-local permission generations are not restorable settings.
  static bool neverBackedUp(String key) => const {
      'haley_name_alias_meaning', 'haley_voice_id',
      'haley_memory_recall_policy_v1', 'haley_memory_switch_recall', 'haley_memory_switch_shareOnline',
      'haley_photo_search', 'haley_photo_search_done', 'haley_photo_search_epoch',
      HaleyOwnerCheck.key, HaleyOwnerCheck.twiceKey, HaleyOwnerCheck.allowKey,
    }.contains(key);
  static BackupPart partOf(String key) => _workflow.hasMatch(key) ? BackupPart.workflows : BackupPart.settings;

  static Map<String, Object?> _typed(Object? v) => switch (v) {
        bool b => {'t': 'b', 'v': b},
        int i => {'t': 'i', 'v': i},
        double d => {'t': 'd', 'v': d},
        String s => {'t': 's', 'v': s},
        List l => {'t': 'l', 'v': [for (final e in l) '$e']},
        _ => {'t': 'x'},
      };

  /// The text parts of a backup; memory is left out when its store cannot be read.
  Future<({Map<String, String> parts, List<String> skipped})> gather() async {
    final prefs = await _prefs();
    final workflows = <String, Object?>{}, settings = <String, Object?>{};
    for (final k in prefs.getKeys()) {
      if (isSecretKey(k) || neverBackedUp(k)) continue;
      // Sealed personal text goes into the (passphrase-encrypted) backup opened, so it can be
      // restored on another phone, whose Keystore key is different (S-9).
      final raw = prefs.get(k);
      final v = _typed(raw is String && HaleySealedPrefs.keys.contains(k) ? await HaleySealedPrefs.open(k, raw) : raw);
      if (v['t'] == 'x') continue;
      (partOf(k) == BackupPart.workflows ? workflows : settings)[k] = v;
    }
    final skipped = <String>[];
    final parts = <String, String>{
      BackupPart.workflows.file: jsonEncode(workflows),
      BackupPart.settings.file: jsonEncode(settings),
      'manifest.json': jsonEncode({'haleyBackup': 1, 'created': _clock().toUtc().toIso8601String()}),
    };
    final mem = await _memory.load();
    if (mem.status == BackendStatus.ok && mem.payload != null) {
      final copy = OwnerMemory.transferableSnapshot(mem.payload!);
      if (copy != null) {
        parts[BackupPart.memory.file] = jsonEncode({'payload': copy});
      } else {
        skipped.add('memory (its store could not be read)');
      }
    } else if (mem.status != BackendStatus.empty) {
      skipped.add('memory (its store could not be read)');
    }
    return (parts: parts, skipped: skipped);
  }

  /// Seals a backup with [passphrase]. Returns the new file, or why not.
  Future<({BackupFile? file, String message})> create(String passphrase) async {
    if (passphrase.length < minPassphrase) {
      return (file: null, message: 'Use a passphrase of at least $minPassphrase characters.');
    }
    final g = await gather();
    final raw = await _invoke('export', {'passphrase': passphrase, 'parts': g.parts});
    if (raw?['status'] != 'OK') return (file: null, message: 'The backup could not be written.');
    final file = BackupFile('${raw!['path']}', '${raw['name']}', (raw['size'] as num?)?.toInt() ?? 0, _clock());
    final note = g.skipped.isEmpty ? '' : ' Left out: ${g.skipped.join(', ')}.';
    return (file: file, message: 'Backed up to ${file.name}. Keep the passphrase safe: without it the file cannot be opened.$note');
  }

  Future<List<BackupFile>> list() async {
    final raw = await _invoke('list');
    final items = raw?['items'];
    if (items is! List) return const [];
    return [
      for (final i in items)
        if (i is Map)
          BackupFile('${i['path']}', '${i['name']}', (i['size'] as num?)?.toInt() ?? 0,
              DateTime.fromMillisecondsSinceEpoch((i['modified'] as num?)?.toInt() ?? 0),
              own: i['own'] != false),
    ];
  }

  Future<bool> delete(BackupFile f) async => await _channel.invokeMethod<bool>('delete', {'path': f.path}).catchError((_) => false) ?? false;

  /// Opens a backup for review. Nothing is changed.
  Future<({BackupContents? contents, String? why})> open(BackupFile f, String passphrase) async {
    final raw = await _invoke('open', {'path': f.path, 'passphrase': passphrase});
    switch (raw?['status']) {
      case 'OK':
        final parts = (raw!['parts'] as Map?)?.cast<String, String>() ?? const {};
        DateTime? created;
        try {
          created = DateTime.tryParse('${(jsonDecode(parts['manifest.json'] ?? '{}') as Map)['created']}')?.toLocal();
        } on FormatException {
          created = null;
        }
        return (
          contents: BackupContents({
            for (final p in BackupPart.values)
              if (parts[p.file] != null) p: parts[p.file]!,
          }, created, memoryRevision: parts.containsKey(BackupPart.memory.file) && _memory is CheckedMemoryBackend
              ? BackupContents.revision(await _memory.loadChecked()) : null),
          why: null,
        );
      case 'WRONG_PASSPHRASE':
        return (contents: null, why: 'That passphrase does not open this backup (or the file was changed).');
      case 'NOT_BACKUP':
        return (contents: null, why: 'That file is not a Haley backup.');
      default:
        return (contents: null, why: 'The backup could not be opened.');
    }
  }

  /// Replaces the chosen parts with the backup's. Call only after the owner confirmed.
  Future<String> restore(BackupContents c, Set<BackupPart> parts) async {
    final done = <String>[], failed = <String>[];
    // Compare with the snapshot captured before showing the confirmation.
    // A stale restore must stop before it can change any selected preferences.
    if (parts.contains(BackupPart.memory)) {
      const retry = 'Memory changed or is unavailable. Nothing was restored. Reopen the backup and try again.';
      final expected = c.memoryRevision;
      final memory = _memory;
      if (expected == null || memory is! CheckedMemoryBackend) return retry;
      final BackendSnapshot now;
      final String? carried;
      try {
        final payload = (jsonDecode(c.parts[BackupPart.memory]!) as Map)['payload'];
        now = await memory.loadChecked();
        if (BackupContents.revision(now) != expected || payload is! String) return retry;
        // Exact historical scrubbing can be expensive on a legacy backup.
        // Do it off the UI isolate; the final write still checks the native
        // incarnation after this wait, so the worker cannot publish by itself.
        carried = await compute(_prepareRestoredMemory, (payload, now.payload),
            debugLabel: 'Haley backup memory scrub');
      } on Object {
        return retry;
      }
      if (carried == null) return retry;
      final result = await memory.commitChecked(now, carried);
      if (result.status == BackendStatus.conflict) return retry;
      if (result.status != BackendStatus.ok) {
        return 'I could not verify the memory restore. Check memory before trying again.';
      }
    }
    final prefs = await _prefs();
    for (final p in parts.intersection({BackupPart.workflows, BackupPart.settings})) {
      final raw = c.parts[p];
      if (raw == null) continue;
      try {
        final map = (jsonDecode(raw) as Map).cast<String, Object?>();
        for (final e in map.entries) {
          if (isSecretKey(e.key) || neverBackedUp(e.key) || e.value is! Map) continue;
          final v = e.value as Map;
          // Learned choices merge: nothing forgotten since the backup comes back (plan v3 R1-4).
          if (e.key == HaleyExperience.storeKey) {
            if (v['t'] == 's' && v['v'] is String && !await _experience.restore(v['v'] as String)) {
              failed.add('learned choices');
            }
            continue;
          }
          switch (v['t']) {
            case 'b' when v['v'] is bool:
              await prefs.setBool(e.key, v['v'] as bool);
            case 'i' when v['v'] is int:
              await prefs.setInt(e.key, v['v'] as int);
            case 'd' when v['v'] is num:
              await prefs.setDouble(e.key, (v['v'] as num).toDouble());
            case 's' when v['v'] is String:
              HaleySealedPrefs.keys.contains(e.key)
                  ? await HaleySealedPrefs.write(prefs, e.key, v['v'] as String)
                  : await prefs.setString(e.key, v['v'] as String);
            case 'l' when v['v'] is List:
              await prefs.setStringList(e.key, [for (final s in v['v'] as List) '$s']);
          }
        }
        done.add(p.title.toLowerCase());
      } on Object {
        failed.add(p.title.toLowerCase());
      }
    }
    if (parts.contains(BackupPart.memory)) done.add('memory');
    if (done.isEmpty && failed.isEmpty) return 'Nothing was restored.';
    final head = done.isEmpty ? '' : 'Restored ${done.join(', ')}. Restart Haley so every screen picks it up.';
    final tail = failed.isEmpty ? '' : ' Could not restore ${failed.join(', ')}; those stayed as they were.';
    return '$head$tail'.trim();
  }

  Future<Map<Object?, Object?>?> _invoke(String method, [Object? args]) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
