// MiniLM re-ranking for owner memory (Studio HaleySemanticEncoder +
// HaleyMemoryRanker weights), on the device, in RAM only.
//
// OwnerMemory.querySemantic calls this only when the plain word match found
// nothing, and drops any result that changed while scoring.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'owner_memory.dart';

typedef SemanticBatch = Future<List<double>> Function(String query, List<String> keys, List<String> texts);

final class DeviceSemanticScorer implements SemanticScorer {
  DeviceSemanticScorer([SemanticBatch? use]) : _batch = use ?? batch, _usesChannel = use == null;
  final SemanticBatch _batch;
  final bool _usesChannel;

  static const _channel = MethodChannel('haley/semantic');

  /// How near each text is in meaning. A key names one text for good, so its reading can be kept.
  static Future<List<double>> batch(String q, List<String> keys, List<String> texts, {int? budgetMs}) async {
    final r = await _channel.invokeListMethod<num>('score', {
      'query': q, 'keys': keys, 'texts': texts, if (budgetMs != null) 'budgetMs': budgetMs,
    });
    return [for (final v in r ?? const <num>[]) v.toDouble()];
  }

  /// Call when memory is locked, wiped or the owner leaves: drops cached vectors.
  static Future<void> clear() async {
    try {
      await _channel.invokeMethod<bool>('clear');
    } on PlatformException {
      // no encoder in this build
    } on MissingPluginException {
      // not on Android
    }
  }

  @override
  Future<Map<String, double>> score(String query, List<MemoryEntry> live) => _score(query, live);

  Future<Map<String, double>> scoreWithin(String query, List<MemoryEntry> live, Duration budget) =>
      _score(query, live, budgetMs: budget.inMilliseconds.clamp(1, 600).toInt());

  Future<Map<String, double>> _score(String query, List<MemoryEntry> live, {int? budgetMs}) async {
    if (live.isEmpty) return const {};
    // Match HaleySemanticBridge.score before hashing or transferring any
    // entries. Android rejects oversized batches and returns unscored zeros
    // for unsupported queries. Callers use lexical recall on unavailability.
    if (live.length > 500 || query.length > 900 || query.trim().isEmpty) {
      throw StateError('Outside local encoder limits.');
    }
    final texts = [for (final e in live) '${e.subject} ${e.value}'];
    // A restore can reuse an id and version, and the hybrid ranker uses some
    // view-local ids. Never reuse a vector for changed text, even at the same
    // apparent identity. This fingerprint is used only in the in-memory encoder.
    final keys = [for (final (i, e) in live.indexed)
      '${e.id}:${sha256.convert(utf8.encode(texts[i]))}:${e.version}'];
    final sem = await (_usesChannel && budgetMs != null
        ? batch(query, keys, texts, budgetMs: budgetMs) : _batch(query, keys, texts));
    if (sem.length != live.length) throw StateError('Semantic batch size mismatch.');
    if (sem.any((v) => !v.isFinite || v < -1 || v > 1)) {
      throw StateError('Invalid local cosine score.');
    }
    final want = _tokens(query);
    final out = <String, double>{};
    for (var i = 0; i < live.length; i++) {
      final have = _tokens(texts[i]);
      final lex = want.isEmpty ? 0.0 : want.where(have.contains).length / want.length;
      if (sem[i] >= 0.30 || lex >= 0.45) out[live[i].id] = 0.80 * sem[i] + 0.20 * lex;
    }
    return out;
  }

  static const _stop = {'the', 'and', 'was', 'with', 'show', 'picture', 'about', 'haley', 'what'};
  static Set<String> _tokens(String s) => s
      .toLowerCase()
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .where((t) => t.length > 2 && !_stop.contains(t))
      .toSet();
}
