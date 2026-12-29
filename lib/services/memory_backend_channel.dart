// Production owner-memory backend: the native SealedMemoryStore over
// MethodChannel "haley/owner_memory" (Android only). Any channel failure is
// reported as UNREADABLE or WRITE_FAILED; there is no plaintext fallback.
import 'package:flutter/services.dart';

import 'memory_backend.dart';

final class ChannelMemoryBackend implements CheckedMemoryBackend {
  ChannelMemoryBackend([MethodChannel? channel]) : _ch = channel ?? const MethodChannel('haley/owner_memory');
  final MethodChannel _ch;

  static final _stamp = RegExp(r'^[a-f0-9]{64}$');

  bool _isChecked(BackendSnapshot s) =>
      (s.status == BackendStatus.ok || s.status == BackendStatus.empty) &&
      s.version >= 0 && s.stamp != null && _stamp.hasMatch(s.stamp!);

  @override
  Future<BackendSnapshot> loadChecked() async {
    final s = await _call('loadChecked', null, BackendStatus.unreadable);
    if ((s.status == BackendStatus.ok || s.status == BackendStatus.empty) && !_isChecked(s)) {
      return const BackendSnapshot(BackendStatus.unreadable, -1);
    }
    return s;
  }

  @override
  Future<BackendSnapshot> commitChecked(BackendSnapshot reviewed, String payload) async {
    if (!_isChecked(reviewed)) return const BackendSnapshot(BackendStatus.badRequest, -1);
    return _call('commitChecked',
        {'expected': reviewed.version, 'stamp': reviewed.stamp, 'payload': payload},
        BackendStatus.writeFailed);
  }

  @override
  Future<BackendSnapshot> load() => _call('load', null, BackendStatus.unreadable);

  @override
  Future<BackendSnapshot> commit(int expected, String payload) =>
      _call('commit', {'expected': expected, 'payload': payload}, BackendStatus.writeFailed);

  @override
  Future<BackendSnapshot> reset() => _call('reset', null, BackendStatus.writeFailed);

  Future<BackendSnapshot> _call(String method, Object? args, BackendStatus onError) async {
    try {
      return BackendSnapshot.fromMap(await _ch.invokeMethod<Object?>(method, args));
    } on PlatformException {
      return BackendSnapshot(onError, -1);
    } on MissingPluginException {
      return BackendSnapshot(onError, -1);
    }
  }
}
