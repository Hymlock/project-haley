// RAM co-existence controller (plan: "Model Vault hot-swap & RAM co-existence
// controller"). Haley's big local models (chat, vision, image, audio,
// translation) each load for a job and free afterwards. This makes sure only
// one big model is resident at a time, checks free RAM before loading, and
// lets a voice turn go ahead of queued background work. Speech recognition,
// wake word and the semantic encoder are small and always allowed.
import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';

enum ModelKind { chat, vision, image, audio, translation }

final class MemoryInfo {
  const MemoryInfo({required this.availableBytes, required this.lowMemory});
  final int availableBytes;
  final bool lowMemory;
}

typedef MemoryProbe = Future<MemoryInfo> Function();

final class ModelBusy implements Exception {
  const ModelBusy(this.message);
  final String message;
  @override
  String toString() => message;
}

final class HaleyModelManager {
  HaleyModelManager({MemoryProbe? memory, int Function(ModelKind)? needBytes})
      : _memory = memory ?? _channelMemory,
        _need = needBytes ?? defaultNeed;

  final MemoryProbe _memory;
  final int Function(ModelKind) _need;
  final Queue<_Waiter> _queue = Queue();
  ModelKind? _running;
  bool _busy = false; // stays true across a hand-off so no newcomer slips in

  static const _gb = 1024 * 1024 * 1024;
  static const _mb = 1024 * 1024;

  /// Working-set estimates (weights mmapped + context). The heavy chat slot
  /// should pass its own file size + 512 MB through [needBytes].
  static int defaultNeed(ModelKind k) => switch (k) {
        ModelKind.chat => 2 * _gb + 768 * _mb,
        ModelKind.vision => 640 * _mb,
        ModelKind.image => 1536 * _mb,
        ModelKind.audio => 1280 * _mb,
        ModelKind.translation => 1152 * _mb,
      };

  /// A language pack for one direction (Opus-MT: about 115 MB of weights, run by ONNX Runtime
  /// with a short context). Measured peak goes here once the Motorola fit run has it.
  static const packBytes = 320 * _mb;

  /// Head-room left for Android and the app itself.
  static const reserveBytes = 384 * _mb;

  ModelKind? get running => _running;

  /// Runs [job] when no other big model is loaded and RAM allows. A voice
  /// (owner-is-waiting) job jumps ahead of queued background jobs.
  /// [needBytes] replaces the kind's estimate when the caller knows the smaller model it runs.
  Future<T> run<T>(ModelKind kind, Future<T> Function() job, {bool voice = false, int? needBytes}) async {
    // Part of a job that already has the place: waiting for it here would wait forever.
    if (Zone.current[this] == true) return job();
    if (_busy) {
      final w = _Waiter(voice);
      if (voice) {
        _queue.addFirst(w);
      } else {
        if (_queue.length >= 4) throw const ModelBusy('Haley is busy with other models. Try again shortly.');
        _queue.addLast(w);
      }
      await w.ready.future;
    }
    _busy = true;
    _running = kind;
    try {
      final m = await _memory();
      final need = (needBytes ?? _need(kind)) + reserveBytes;
      if (m.lowMemory || m.availableBytes < need) {
        final freeMb = m.availableBytes ~/ _mb, needMb = need ~/ _mb;
        throw ModelBusy('Not enough free memory for that model ($freeMb MB free, about $needMb MB needed). Close some apps and try again.');
      }
      return await runZoned(job, zoneValues: {this: true});
    } finally {
      _running = null;
      if (_queue.isNotEmpty) {
        _queue.removeFirst().ready.complete();
      } else {
        _busy = false;
      }
    }
  }

  static const _channel = MethodChannel('haley/memory');
  static Future<MemoryInfo> _channelMemory() async {
    final Map<String, Object?>? r;
    try {
      r = await _channel.invokeMapMethod<String, Object?>('info');
    } on MissingPluginException {
      return const MemoryInfo(availableBytes: 64 * _gb, lowMemory: false); // not a phone: nothing to measure
    }
    return MemoryInfo(availableBytes: (r?['available'] as int?) ?? 0, lowMemory: r?['low'] == true);
  }
}

final class _Waiter {
  _Waiter(this.voice);
  final bool voice;
  final Completer<void> ready = Completer<void>();
}
