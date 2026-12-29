// Storage contract for owner memory: one opaque UTF-8 payload with an
// integer version, written only by compare-and-set with verified read-back.
//
// Production (Android): MethodChannel "haley/owner_memory" backed by
// SealedMemoryStore (Keystore AES-256-GCM, no-backup app-private folder,
// one serialized native write path). See memory_backend_channel.dart.
//
// FileMemoryBackend below is for host tests and desktop development only.
// It is plaintext and must never be used on a device.
import 'dart:io';
import 'dart:math';

enum BackendStatus { ok, empty, conflict, tooLarge, writeFailed, unreadable, badRequest, busy, locked }

final class BackendSnapshot {
  const BackendSnapshot(this.status, this.version, [this.payload, this.stamp]);
  final BackendStatus status;

  /// Store version; 0 when empty. On CONFLICT, the version actually stored.
  final int version;

  /// Only for OK.
  final String? payload;

  /// A checked native store identity. It is never derived from owner text.
  final String? stamp;

  static BackendSnapshot fromMap(Object? raw) {
    if (raw is! Map) return const BackendSnapshot(BackendStatus.unreadable, -1);
    final name = raw['status'];
    final v = raw['version'];
    final p = raw['payload'];
    final stamp = raw['stamp'];
    final status = BackendStatus.values.where((s) => _native(s) == name).firstOrNull;
    if (status == null || v is! int || (status == BackendStatus.ok && p is! String)) {
      return const BackendSnapshot(BackendStatus.unreadable, -1);
    }
    return BackendSnapshot(status, v, status == BackendStatus.ok ? p as String : null,
        stamp is String ? stamp : null);
  }

  static String _native(BackendStatus s) => switch (s) {
        BackendStatus.ok => 'OK',
        BackendStatus.empty => 'EMPTY',
        BackendStatus.conflict => 'CONFLICT',
        BackendStatus.tooLarge => 'TOO_LARGE',
        BackendStatus.writeFailed => 'WRITE_FAILED',
        BackendStatus.unreadable => 'UNREADABLE',
        BackendStatus.badRequest => 'BAD_REQUEST',
        BackendStatus.busy => 'BUSY',
        BackendStatus.locked => 'LOCKED',
      };
}

abstract interface class MemoryBackend {
  /// Same cap as SealedMemoryStore.MAX_PAYLOAD (UTF-8 bytes).
  static const maxPayloadBytes = 4 << 20;

  Future<BackendSnapshot> load();

  /// Stores [payload] as version expected+1 only if the store is at [expected].
  Future<BackendSnapshot> commit(int expected, String payload);

  /// Owner-chosen fresh start; the only way out of UNREADABLE.
  Future<BackendSnapshot> reset();
}

/// A backend that can match the reviewed store incarnation inside its writer
/// lock. Do not emulate this capability with a read then a numerical commit.
abstract interface class CheckedMemoryBackend implements MemoryBackend {
  Future<BackendSnapshot> loadChecked();
  Future<BackendSnapshot> commitChecked(BackendSnapshot reviewed, String payload);
}

/// Host/desktop only: plaintext file `HMF1 <version>\n<payload>`.
/// A file without that header (schema-1 era) reads as version 0.
/// Lock: exclusive creation of `<file>.lock`. There is no time-based eviction,
/// so a slow live writer is never evicted; a lock left by a crashed process
/// reads as BUSY until someone removes it (acceptable for a dev backend only).
final class FileMemoryBackend implements MemoryBackend {
  FileMemoryBackend(String path, {this.commitHook}) : _file = File(path);
  final File _file;

  /// Test hook: called with 'before-write' and 'after-write'.
  final void Function(String stage)? commitHook;
  static const _tries = 200; // ~4 s at 20 ms
  final _rand = Random.secure();

  File get _lock => File('${_file.path}.lock');
  File get _tmp => File('${_file.path}.tmp');

  @override
  Future<BackendSnapshot> load() async => _locked(_read);

  @override
  Future<BackendSnapshot> commit(int expected, String payload) async {
    if (expected < 0) return const BackendSnapshot(BackendStatus.badRequest, -1);
    final text = 'HMF1 ${expected + 1}\n$payload';
    if (_utf8Len(payload) > MemoryBackend.maxPayloadBytes) return const BackendSnapshot(BackendStatus.tooLarge, -1);
    return _locked(() {
      final now = _read();
      if (now.status == BackendStatus.unreadable || now.status == BackendStatus.busy) return now;
      if (now.version != expected) return BackendSnapshot(BackendStatus.conflict, now.version);
      final previous = _file.existsSync() ? _file.readAsStringSync() : null;
      try {
        commitHook?.call('before-write');
        _tmp.writeAsStringSync(text, flush: true);
        _tmp.renameSync(_file.path);
        commitHook?.call('after-write');
        if (_file.readAsStringSync() != text) throw const FileSystemException('read-back mismatch');
      } catch (_) {
        try {
          if (_tmp.existsSync()) _tmp.deleteSync();
          if (previous == null) {
            if (_file.existsSync()) _file.deleteSync();
          } else {
            _file.writeAsStringSync(previous, flush: true);
          }
        } catch (_) {}
        return BackendSnapshot(BackendStatus.writeFailed, now.version);
      }
      return BackendSnapshot(BackendStatus.ok, expected + 1, payload);
    });
  }

  @override
  Future<BackendSnapshot> reset() async => _locked(() {
        if (_file.existsSync()) _file.deleteSync();
        return const BackendSnapshot(BackendStatus.empty, 0);
      });

  BackendSnapshot _read() {
    if (_tmp.existsSync()) _tmp.deleteSync();
    if (!_file.existsSync()) return const BackendSnapshot(BackendStatus.empty, 0);
    String text;
    try {
      text = _file.readAsStringSync();
    } on FileSystemException {
      return const BackendSnapshot(BackendStatus.busy, -1);
    } on FormatException {
      return const BackendSnapshot(BackendStatus.unreadable, -1);
    }
    final m = RegExp(r'^HMF1 (\d+)\n').firstMatch(text);
    if (m == null) return BackendSnapshot(BackendStatus.ok, 0, text);
    return BackendSnapshot(BackendStatus.ok, int.parse(m.group(1)!), text.substring(m.end));
  }

  BackendSnapshot _locked(BackendSnapshot Function() body) {
    _lock.parent.createSync(recursive: true);
    final token = '${_rand.nextInt(1 << 32)}-${_rand.nextInt(1 << 32)}';
    var held = false;
    for (var i = 0; i < _tries && !held; i++) {
      try {
        _lock.createSync(exclusive: true);
        _lock.writeAsStringSync(token, flush: true);
        held = true;
      } on FileSystemException {
        sleep(const Duration(milliseconds: 20));
      }
    }
    if (!held) return const BackendSnapshot(BackendStatus.busy, -1);
    try {
      return body();
    } finally {
      try {
        if (_lock.readAsStringSync() == token) _lock.deleteSync();
      } catch (_) {}
    }
  }

  static int _utf8Len(String s) {
    var n = 0;
    for (final r in s.runes) {
      n += r < 0x80 ? 1 : r < 0x800 ? 2 : r < 0x10000 ? 3 : 4;
    }
    return n;
  }
}

/// In-memory backend for tests that need exact control.
class FakeMemoryBackend implements MemoryBackend {
  int version = 0;
  String? payload;
  BackendStatus? nextCommit; // force a status once

  @override
  Future<BackendSnapshot> load() async => payload == null
      ? BackendSnapshot(BackendStatus.empty, version)
      : BackendSnapshot(BackendStatus.ok, version, payload);

  @override
  Future<BackendSnapshot> commit(int expected, String p) async {
    final forced = nextCommit;
    nextCommit = null;
    if (forced != null) return BackendSnapshot(forced, version);
    if (expected != version) return BackendSnapshot(BackendStatus.conflict, version);
    version++;
    payload = p;
    return BackendSnapshot(BackendStatus.ok, version, p);
  }

  @override
  Future<BackendSnapshot> reset() async {
    payload = null;
    version = 0;
    return const BackendSnapshot(BackendStatus.empty, 0);
  }
}
