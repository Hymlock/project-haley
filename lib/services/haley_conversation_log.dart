// What the owner asked and what Haley answered, newest last: the history that sits one
// swipe below the Haley screen. Kept on this phone only (app preferences), bounded, and
// cleared by the owner. Words are stored here because the owner asked to see them again;
// nothing is logged to the system log.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class HaleyExchange {
  const HaleyExchange(this.at, this.asked, this.reply);

  final DateTime at;
  final String asked;
  final String reply;

  Map<String, Object> toJson() => {'at': at.millisecondsSinceEpoch, 'asked': asked, 'reply': reply};

  static HaleyExchange? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final at = raw['at'];
    if (at is! int) return null;
    return HaleyExchange(
      DateTime.fromMillisecondsSinceEpoch(at),
      '${raw['asked'] ?? ''}',
      '${raw['reply'] ?? ''}',
    );
  }
}

class HaleyConversationLog extends ChangeNotifier {
  HaleyConversationLog._();
  static final HaleyConversationLog instance = HaleyConversationLog._();

  static const storageKey = 'haley_conversation_log_v1';
  static const maxEntries = 200;

  final List<HaleyExchange> _entries = [];
  bool _loaded = false;

  List<HaleyExchange> get entries => List.unmodifiable(_entries);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = jsonDecode(prefs.getString(storageKey) ?? '[]');
      if (raw is List) {
        _entries
          ..clear()
          ..addAll(raw.map(HaleyExchange.fromJson).whereType<HaleyExchange>());
      }
    } catch (_) {
      _entries.clear();
    }
    notifyListeners();
  }

  /// Records the current request and reply. A reply that arrives for the request already at
  /// the end of the list completes that entry instead of adding another.
  ///
  /// [settled] is false while she is still working on [asked]: [reply] is then the last one
  /// she gave, which belongs to the request before (phone, Dec 11: each request was listed
  /// twice, first with the previous answer).
  Future<void> note(String asked, String reply, {DateTime? now, bool settled = true}) async {
    final a = asked.trim();
    final r = settled ? reply.trim() : '';
    if (a.isEmpty && r.isEmpty) return;
    await load();
    final last = _entries.isEmpty ? null : _entries.last;
    // The request was cleared after its answer: the same reply is not a new exchange.
    if (a.isEmpty && last != null && last.reply == r) return;
    if (!settled && last != null && last.asked == a && last.reply.isEmpty) return;
    if (last != null && last.asked == a && last.reply == r) return;
    if (last != null && last.asked == a && (last.reply.isEmpty || r.startsWith(last.reply))) {
      _entries[_entries.length - 1] = HaleyExchange(last.at, a, r);
    } else {
      _entries.add(HaleyExchange(now ?? DateTime.now(), a, r));
      if (_entries.length > maxEntries) _entries.removeRange(0, _entries.length - maxEntries);
    }
    notifyListeners();
    await _save();
  }

  Future<void> clear() async {
    _entries.clear();
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode(_entries.map((e) => e.toJson()).toList()));
  }

  @visibleForTesting
  void resetForTest() {
    _entries.clear();
    _loaded = false;
  }
}
