import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'haley_learned_meaning.dart';

typedef LegacyAliasReader = Object? Function(String key);

/// Read-only preflight for moving legacy name choices into the sealed hub.
/// No routing, logging, writes, or enrollment of a lesson happen here.
final class HaleyLegacyLessonInventory {
  HaleyLegacyLessonInventory._(
    List<({String phrase, String request})> meanings,
    Map<String, int> namesNeedingReview,
    Set<String> unreadableKinds,
    this.unrecognizedMeanings,
    this.available,
  ) : meanings = List.unmodifiable(meanings),
      namesNeedingReview = Map.unmodifiable(namesNeedingReview),
      unreadableKinds = Set.unmodifiable(unreadableKinds);

  // These are recognized static labels matched to the existing voice route, not
  // raw legacy prompts. A row is not proof that the owner explicitly opted in.
  final List<({String phrase, String request})> meanings;
  // Only counts leave the alias parser for dynamic identities.
  final Map<String, int> namesNeedingReview;
  final Set<String> unreadableKinds;
  final int unrecognizedMeanings;
  final bool available;

  static const _kinds = ['meaning', 'app', 'shortcut', 'contact'];

  static Future<HaleyLegacyLessonInventory> inspectLocal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return inspect(prefs.get);
    } on Object {
      return HaleyLegacyLessonInventory._([], {}, _kinds.toSet(), 0, false);
    }
  }

  static HaleyLegacyLessonInventory inspect(LegacyAliasReader read) {
    final meanings = <({String phrase, String request})>[];
    final review = <String, int>{};
    final unreadable = <String>{};
    var unrecognized = 0;
    for (final kind in _kinds) {
      try {
        final raw = read('haley_name_alias_$kind');
        if (raw == null) continue;
        // Existing writers retain at most 200 choices. Reject malformed stores
        // rather than silently presenting an incomplete inventory as migration-ready.
        if (raw is! String || raw.length > 128 * 1024) {
          unreadable.add(kind);
          continue;
        }
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic> ||
            decoded.length > 200 ||
            decoded.entries.any(
              (e) =>
                  e.key.trim().isEmpty ||
                  e.value is! String ||
                  (e.value as String).trim().isEmpty,
            )) {
          unreadable.add(kind);
          continue;
        }
        if (kind != HaleyLearnedMeaning.kind) {
          if (decoded.isNotEmpty) review[kind] = decoded.length;
          continue;
        }
        for (final e in decoded.entries) {
          final request = HaleyLearnedMeaning.places[e.key]?[e.value as String];
          if (request == null) {
            unrecognized++;
          } else {
            meanings.add((phrase: e.key, request: request));
          }
        }
      } on Object {
        unreadable.add(kind);
      }
    }
    meanings.sort((a, b) => a.phrase.compareTo(b.phrase));
    return HaleyLegacyLessonInventory._(
      meanings,
      review,
      unreadable,
      unrecognized,
      true,
    );
  }
}
