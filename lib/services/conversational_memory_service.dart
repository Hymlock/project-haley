import 'dart:convert';
import 'haley_sealed_prefs.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_memory.dart';

/// A remembered fact or user preference that persists across sessions.
class MemoryFact {
  final String id;
  final String fact;
  final String category; // 'preference', 'personal', 'work', 'habit'
  final DateTime createdAt;

  const MemoryFact({
    required this.id,
    required this.fact,
    this.category = 'personal',
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'fact': fact,
        'category': category,
        'createdAt': createdAt.toIso8601String(),
      };

  factory MemoryFact.fromJson(Map<String, dynamic> json) => MemoryFact(
        id: json['id'] as String? ?? UniqueKey().toString(),
        fact: json['fact'] as String? ?? '',
        category: json['category'] as String? ?? 'personal',
        createdAt: json['createdAt'] != null
            ? DateTime.tryParse(json['createdAt'].toString()) ?? DateTime.now()
            : DateTime.now(),
      );
}

/// Persistent memory service:
/// 1. Remembers short-term conversation context across app restarts.
/// 2. Remembers long-term user facts, preferences, and habits.
/// 3. Injects user memory into AI system prompts.
/// 4. Provides full privacy controls (view, delete individually, wipe all).
class ConversationalMemoryService extends ChangeNotifier {
  ConversationalMemoryService._();
  static final ConversationalMemoryService instance =
      ConversationalMemoryService._();

  static const _factsKey = 'jarvis_memory_facts_v1';
  static const _historyKey = 'jarvis_memory_history_v1';
  static const _maxHistoryMessages = 20;

  final List<MemoryFact> _facts = [];
  final List<Map<String, String>> _persistedHistory = [];
  bool _initialized = false;

  /// Haley: conversation history stays off until it can be stored encrypted.
  /// Nothing new is written to plaintext while this is false.
  static bool historyEnabled = false;

  /// Active context: always empty. Facts live in the encrypted owner memory now
  /// (OwnerMemory via JarvisMemoryGate). Old plaintext facts are not erased
  /// automatically; see [legacyFacts].
  List<MemoryFact> get facts => const [];

  /// Facts saved by the earlier Jarvis build, for the owner's privacy view only
  /// (review, delete, wipe). They are never put in prompts or other features.
  List<MemoryFact> get legacyFacts => List.unmodifiable(_facts);

  List<Map<String, String>> get persistedHistory =>
      historyEnabled ? List.unmodifiable(_persistedHistory) : const [];

  Future<void> reloadSyncedHistory() async {
    _initialized = false;
    await init();
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    final prefs = await SharedPreferences.getInstance();

    // 1. Load long-term facts
    final factsRaw = prefs.getString(_factsKey);
    if (factsRaw != null && factsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(factsRaw);
        if (decoded is List) {
          _facts.clear();
          for (final item in decoded) {
            if (item is Map) {
              _facts.add(
                MemoryFact.fromJson(item.map((k, v) => MapEntry('$k', v))),
              );
            }
          }
        }
      } catch (_) {}
    }

    // 2. Load short-term history across sessions
    final historyRaw = await HaleySealedPrefs.read(prefs, _historyKey);
    if (historyRaw != null && historyRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(historyRaw);
        if (decoded is List) {
          _persistedHistory.clear();
          for (final item in decoded) {
            if (item is Map) {
              _persistedHistory.add({
                'role': item['role']?.toString() ?? 'user',
                'content': item['content']?.toString() ?? '',
              });
            }
          }
        }
      } catch (_) {}
    }

    notifyListeners();
  }

  Future<void> _persistFacts() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _factsKey,
      jsonEncode(_facts.map((f) => f.toJson()).toList()),
    );
    notifyListeners();
  }

  Future<void> _persistHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await HaleySealedPrefs.write(
      prefs,
      _historyKey,
      jsonEncode(_persistedHistory),
    );
  }

  /// Adds a short-term message pair to cross-session memory.
  Future<void> recordTurn(String userText, String assistantText) async {
    // Haley: no plaintext transcripts and no automatic fact capture. Memory is
    // saved only through the owner-confirmed encrypted path.
    if (!historyEnabled) return;
    await init();
    _persistedHistory.add({'role': 'user', 'content': userText.trim()});
    _persistedHistory.add({'role': 'assistant', 'content': assistantText.trim()});
    if (_persistedHistory.length > _maxHistoryMessages) {
      _persistedHistory.removeRange(
        0,
        _persistedHistory.length - _maxHistoryMessages,
      );
    }
    await _persistHistory();
  }

  /// Haley: plaintext fact saving is retired. New facts must go through the
  /// owner-confirmed encrypted memory (JarvisMemoryGate / typed memory screen).
  /// Returns an unsaved fact so old callers (proactive suggestions, the old
  /// settings field) keep compiling, but nothing is stored.
  Future<MemoryFact> addFact(String fact, {String category = 'personal'}) async =>
      MemoryFact(id: 'unsaved', fact: fact.trim(), category: category, createdAt: DateTime.now());

  /// Removes an individual fact from memory.
  Future<void> deleteFact(String id) async {
    await init();
    _facts.removeWhere((f) => f.id == id);
    await _persistFacts();
  }

  /// Privacy: Clears all stored long-term facts.
  Future<void> clearAllFacts() async {
    await init();
    _facts.clear();
    await _persistFacts();
  }

  /// Privacy: Clears conversation session history.
  Future<void> clearAllHistory() async {
    await init();
    _persistedHistory.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_historyKey);
    notifyListeners();
  }

  /// Privacy: Complete wipe of all conversational memory.
  Future<void> wipeAll() async {
    await clearAllFacts();
    await clearAllHistory();
  }

  /// Jarvis's prompt hook for memory, now fed by Haley's one memory (HaleyMemory): the few
  /// encrypted memories that matter for the current request, picked by HaleyMemory.prepare.
  /// [local] is true when the model runs on this phone; online models get memories only
  /// with the owner's "Share memories with online models" switch. Legacy plaintext facts
  /// never reach a model.
  String buildMemoryContext({bool local = false}) => HaleyMemory.instance.contextForPrompt(local: local);
}

