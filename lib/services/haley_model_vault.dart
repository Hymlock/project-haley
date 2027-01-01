// Model Vault: one-tap setup of Haley's large offline model files.
//
// Native side (HaleyModelVault.java) downloads through Android's DownloadManager
// with a revision-pinned backup address, and finds model files already on the
// phone. Every file is placed only after its size and SHA-256 match the
// published file. This side adds the owner's gates: nothing downloads unless
// the Online features switch is on, and nothing is imported until the owner
// confirms on screen.
import 'dart:async';

import 'package:flutter/services.dart';

import 'settings_service.dart';

final class ModelVaultItem {
  const ModelVaultItem({
    required this.id,
    required this.title,
    required this.purpose,
    required this.file,
    required this.size,
    this.present = false,
    this.verified = false,
    this.phase = 'missing',
    this.done = 0,
    this.message = '',
    this.blocked = '',
    this.hash = '',
    this.urls = const [],
  });

  factory ModelVaultItem.fromMap(Map<Object?, Object?> m) => ModelVaultItem(
        id: '${m['id']}',
        title: '${m['title'] ?? m['id']}',
        purpose: '${m['purpose'] ?? ''}',
        file: '${m['file'] ?? ''}',
        size: _int(m['size']),
        present: m['present'] == true,
        verified: m['verified'] == true,
        phase: '${m['phase'] ?? 'missing'}',
        done: _int(m['done']),
        message: '${m['message'] ?? ''}',
        blocked: '${m['blocked'] ?? ''}',
        hash: '${m['hash'] ?? ''}',
        urls: [for (final u in (m['urls'] as List? ?? const [])) '$u'],
      );

  final String id, title, purpose, file;

  /// The published file's SHA-256, and where it is fetched from. Never shown to the owner.
  final String hash;
  final List<String> urls;
  final int size, done;
  final bool present, verified;

  /// missing, downloading, paused, verifying, copying, checking, ready, done, failed.
  final String phase;
  final String message;

  /// Why no model that uses this file can run on this phone; empty when one can.
  final String blocked;

  bool get busy => const {'downloading', 'paused', 'verifying', 'copying', 'checking'}.contains(phase);
  double? get progress => size <= 0 || done <= 0 ? null : (done / size).clamp(0.0, 1.0);
}

final class ModelVaultStatus {
  const ModelVaultStatus({
    this.items = const [],
    this.freeBytes,
    this.ramBytes = 0,
    this.online = false,
    this.allFilesAccess = false,
    this.available = true,
    this.summary = '',
    this.bringing,
  });

  factory ModelVaultStatus.fromMap(Map<Object?, Object?> m) => ModelVaultStatus(
        items: [
          for (final raw in (m['items'] as List<Object?>? ?? const []))
            if (raw is Map) ModelVaultItem.fromMap(raw.cast<Object?, Object?>()),
        ],
        freeBytes: _readFreeBytes(m['freeBytes']),
        ramBytes: _int(m['ramBytes']),
        online: m['online'] == true,
        allFilesAccess: m['allFilesAccess'] == true,
        summary: '${m['summary'] ?? ''}',
        bringing: switch (m['bringing']) {
          final Map b => (
              n: _int(b['n']),
              of: _int(b['of']),
              moved: _int(b['moved']),
              over: b['over'] == true,
              left: [for (final l in (b['left'] as List<Object?>? ?? const [])) '$l'],
            ),
          _ => null,
        },
      );

  static const unavailable = ModelVaultStatus(available: false);

  final List<ModelVaultItem> items;
  final int? freeBytes;
  final int ramBytes;
  String get freeSpaceLabel => freeBytes == null ? 'Unknown' : vaultSize(freeBytes!);
  final bool online, allFilesAccess, available;

  /// What this phone does itself and what goes online; empty on a phone with room for everything.
  final String summary;

  /// How bringing in the files on this phone stands since the owner's yes; null when there was none.
  final ({int n, int of, int moved, bool over, List<String> left})? bringing;

  ModelVaultItem? item(String id) {
    for (final i in items) {
      if (i.id == id) return i;
    }
    return null;
  }

  /// Fixed engine dependencies, not model-picker slots. Verified files are
  /// a prerequisite, not a claim the feature has been run on this phone.
  String featureFiles(List<String> ids) {
    if (!available) return 'Haley could not check the local model files.';
    final parts = [for (final id in ids) item(id)];
    if (parts.any((p) => p == null)) return 'Not listed for this Android build.';
    final known = parts.whereType<ModelVaultItem>().toList();
    final blocked = known.where((p) => p.blocked.isNotEmpty).firstOrNull;
    if (blocked != null) return blocked.blocked;
    final busy = known.where((p) => p.busy).firstOrNull;
    if (busy != null) return '${busy.title}: ${busy.phase == 'verifying' || busy.phase == 'checking' ? 'checking the file' : 'setup in progress'}.';
    final missing = known.where((p) => !p.present).map((p) => p.title).toList();
    if (missing.isNotEmpty) return 'Not installed: ${missing.join(', ')}.';
    if (known.any((p) => !p.verified)) return 'Files are present, but not all have been verified.';
    return 'Verified local files are installed.';
  }

  /// The files this phone could use and does not have: what "missing" counts.
  /// A smaller choice for the same work is not missing when the stronger one is here; its own row
  /// still offers it.
  List<ModelVaultItem> get missing => [
        for (final i in items)
          if (!i.present && !i.busy && i.blocked.isEmpty && !(item(_strongerThan[i.id] ?? '')?.present ?? false)) i,
      ];
  static const _strongerThan = {'song-planner-1.7b': 'song-planner-4b'};

  /// Each of them by name, so a count never stands alone; empty when none is missing.
  String get missingWords => [for (final i in missing) '${i.title} (${vaultSize(i.size)})'].join(', ');

  /// True when Haley has at least one of her big chat models in place.
  bool get hasChatModel => items.any((i) => (i.id == 'nemotron' || i.id == 'gemma') && i.present);
  bool get busy => items.any((i) => i.busy);

  /// What one-tap setup fetches on this phone. ChatModel uses Nemotron for both roles on phones
  /// with 9 GiB or more (and keeps Gemma for chat from 13 GiB); smaller phones use Gemma alone.
  /// Gemma and its picture reader are always included, since describing pictures needs them.
  /// A phone too small for those gets the small files that listen, wake and search memory.
  List<String> get recommended {
    if (summary.isNotEmpty) {
      return [
        for (final i in items)
          if (i.blocked.isEmpty && (i.id == 'search' || i.id.startsWith('wake-') || i.id.startsWith('small-'))) i.id,
      ];
    }
    const gib = 1024 * 1024 * 1024;
    final big = ramBytes <= 0 || ramBytes >= 9 * gib;
    return [if (big) 'nemotron', 'gemma', 'gemma-vision'];
  }

  static const reserve = 2 * 1024 * 1024 * 1024;

  List<ModelVaultItem> pendingDownloads(Iterable<String> ids) =>
      ids.toSet().map(item).whereType<ModelVaultItem>()
          .where((i) => !i.present && !i.busy && i.blocked.isEmpty).toList();

  int bytesToFetch(Iterable<String> ids) =>
      pendingDownloads(ids).fold(0, (s, i) => s + i.size);

  // Reserve only the unwritten portion of active arrivals, even if unselected.
  int get activeBytesRemaining => {
    for (final i in items)
      if (!i.present && i.busy) i.id: i.size - i.done.clamp(0, i.size).toInt(),
  }.values.fold(0, (s, bytes) => s + bytes);

  String? preflight(Iterable<String> ids) {
    final bytes = bytesToFetch(ids);
    if (bytes == 0) return null;
    final free = freeBytes;
    if (free == null) return 'Could not check free space. Try again before downloading.';
    final need = bytes + activeBytesRemaining + reserve;
    if (free < need) {
      return 'Not enough space: ${vaultSize(free)} free. The selected files need '
          '${vaultSize(bytes)}, active transfers need ${vaultSize(activeBytesRemaining)} more, '
          'and Haley keeps ${vaultSize(reserve)} spare.';
    }
    return null;
  }
}

/// A model file found on the phone (or picked), waiting for the owner's yes.
final class ModelVaultFind {
  const ModelVaultFind({required this.id, required this.name, required this.size, this.path, this.uri});
  final String id, name;
  final int size;
  final String? path, uri;
}

final class ModelVaultService {
  ModelVaultService({MethodChannel? channel, bool Function()? onlineAllowed})
      : _channel = channel ?? const MethodChannel('com.local.haley/model_vault'),
        _online = onlineAllowed ?? (() => SettingsService.instance.onlineAllowed);

  static final instance = ModelVaultService();

  final MethodChannel _channel;
  final bool Function() _online;

  /// Set when a call was not served by this engine (the wake card serves only "inventory"). An
  /// answer built on such a call is not about the phone, and is never said as if it were (review
  /// Dec 30, #17: "Online features are off", "no broken model downloads" with nothing checked).
  bool missedHere = false;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      missedHere = true;
      return null;
    }
  }

  /// Home voice reads local presence and verification marks only.
  Future<ModelVaultStatus> inventory() async {
    try {
      final raw = await _call<Map<Object?, Object?>>('inventory');
      return raw?['items'] is List
          ? ModelVaultStatus.fromMap(raw!)
          : ModelVaultStatus.unavailable;
    } on PlatformException {
      return ModelVaultStatus.unavailable;
    }
  }

  Future<ModelVaultStatus> status() async {
    try {
      final raw = await _call<Map<Object?, Object?>>('status');
      return raw == null ? ModelVaultStatus.unavailable : ModelVaultStatus.fromMap(raw);
    } on PlatformException {
      return ModelVaultStatus.unavailable;
    }
  }

  /// Starts one download. Returns null when it started, otherwise why not (said to the owner).
  Future<String?> download(String id, {bool wifiOnly = true, bool anyway = false}) async {
    if (!_online()) return 'Turn on Online features in Settings first. Haley stays offline until you do.';
    try {
      return await _call<String>('download', {'id': id, 'wifiOnly': wifiOnly, if (anyway) 'anyway': true});
    } on PlatformException catch (e) {
      return e.message ?? 'The download could not start.';
    }
  }

  /// Starts every missing file in [ids]; returns the first refusal, if any.
  Future<String?> downloadAll(Iterable<String> ids, ModelVaultStatus now, {bool wifiOnly = true}) async {
    if (!_online()) return 'Turn on Online features in Settings first. Haley stays offline until you do.';
    final blocked = now.preflight(ids);
    if (blocked != null) return blocked;
    for (final i in now.pendingDownloads(ids)) {
      final why = await download(i.id, wifiOnly: wifiOnly);
      if (why != null) return '${i.title}: $why';
    }
    return null;
  }

  /// [downloadAll] for files that cannot run here but that the owner wants all the same.
  Future<String?> downloadAnyway(Iterable<String> ids, ModelVaultStatus now) async {
    final want = [for (final id in ids.toSet()) ?now.item(id)].where((i) => !i.present && !i.busy).toList();
    final free = now.freeBytes, need = want.fold(0, (s, i) => s + i.size) + now.activeBytesRemaining + ModelVaultStatus.reserve;
    if (free == null || free < need) return 'Not enough space: ${now.freeSpaceLabel} free, and this needs ${vaultSize(need)} with room to spare.';
    for (final i in want) {
      final why = await download(i.id, anyway: true);
      if (why != null) return '${i.title}: $why';
    }
    return null;
  }

  /// A new place to fetch a file from. The file must still match the published one. Null when kept.
  Future<String?> setAddress(String id, String url) => _call<String>('setAddress', {'id': id, 'url': url});

  /// What the model file at [url] is, from its start only: name, size, and why ('' when Haley can use it here).
  Future<({String name, int size, String why})> peek(String url) async {
    final r = await _call<Map<Object?, Object?>>('peek', {'url': url}) ?? const {};
    return (name: '${r['name'] ?? ''}', size: _int(r['size']), why: '${r['why'] ?? 'Haley could not read that file.'}');
  }

  /// '' when a chat model of this kind and size can be used here, otherwise why not.
  Future<String> judge({required String kind, required String template, required int size}) async =>
      await _call<String>('judge', {'kind': kind, 'template': template, 'size': size}) ?? 'This build cannot take new models.';

  /// Adds a model the owner chose, before its file is here. Its id, or '' when it cannot be one.
  Future<String> addOwn({required String name, required String file, required int size, String hash = '', String url = ''}) async =>
      await _call<String>('addOwn', {'name': name, 'file': file, 'size': size, 'hash': hash, 'url': url}) ?? '';

  /// Takes an added model whose file never came off the list.
  Future<void> dropOwn(String id) => _call<void>('dropOwn', {'id': id});

  Future<void> cancel(String id) => _call<void>('cancel', {'id': id});

  /// Everything the last scan could bring in on one yes: her folders whole, and her loose files.
  List<({String path, String title, int size})> lastTake = const [];

  /// Brings in all of [lastTake] after the owner's one yes: each file is checked, and its original
  /// goes once Haley's own is right. Returns null when it started. It goes on by itself; [status] tells.
  Future<String?> takeIn(Iterable<String> paths) async {
    try {
      return await _call<String>('takeIn', {'paths': paths.toList()});
    } on PlatformException catch (e) {
      return e.message ?? 'Haley could not bring them in.';
    }
  }

  /// Model files already on the phone. Null when Haley may not look (all-files access off).

  /// Other model files the last scan saw, with why Haley cannot use one ('' when she can).
  List<({String name, String path, int size, String why})> lastOthers = const [];

  Future<List<ModelVaultFind>?> scan() async {
    final raw = await _call<Map<Object?, Object?>>('scan');
    if (raw == null || raw['access'] != true) return null;
    lastTake = [
      for (final f in (raw['take'] as List<Object?>? ?? const []))
        if (f is Map) (path: '${f['path']}', title: '${f['title']}', size: _int(f['size'])),
    ];
    lastOthers = [
      for (final f in (raw['others'] as List<Object?>? ?? const []))
        if (f is Map) (name: '${f['name']}', path: '${f['path']}', size: _int(f['size']), why: '${f['why'] ?? ''}'),
    ];
    return [
      for (final f in (raw['found'] as List<Object?>? ?? const []))
        if (f is Map && f['sizeMatches'] == true)
          ModelVaultFind(id: '${f['id']}', name: '${f['name']}', size: _int(f['size']), path: '${f['path']}'),
    ];
  }

  /// Android's file picker; null if nothing was picked or it is not a known model file.
  Future<({ModelVaultFind? find, String? why})> pick() async {
    final raw = await _call<Map<Object?, Object?>>('pick');
    if (raw == null) return (find: null, why: null);
    final id = raw['id'];
    if (id is! String) return (find: null, why: '${raw['name']} is not one of Haley\'s model files.');
    return (find: ModelVaultFind(id: id, name: '${raw['name']}', size: _int(raw['size']), uri: '${raw['uri']}'), why: null);
  }

  /// Call only after the owner confirmed. Returns null when the import started.
  Future<String?> import(ModelVaultFind f, {bool move = false}) async {
    try {
      if (f.uri != null) return await _call<String>('importUri', {'id': f.id, 'uri': f.uri});
      return await _call<String>('importFile', {'id': f.id, 'path': f.path, 'move': move});
    } on PlatformException catch (e) {
      return e.message ?? 'The import could not start.';
    }
  }

  Future<bool> openAccess() async => await _call<bool>('openAccess') ?? false;
}

int? _readFreeBytes(Object? value) {
  final bytes = value is int ? value : int.tryParse('$value');
  return bytes == null || bytes < 0 ? null : bytes;
}

int _int(Object? v) => v is int ? v : (v is num ? v.toInt() : int.tryParse('$v') ?? 0);

String vaultSize(int bytes) => bytes >= 1e9 ? '${(bytes / 1e9).toStringAsFixed(1)} GB' : '${(bytes / 1e6).round()} MB';
