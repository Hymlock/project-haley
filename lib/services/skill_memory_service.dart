import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_sealed_prefs.dart';

import '../models/skill.dart';
import '../models/task_step.dart';

/// Local "macro replay" memory: stores successful action sequences per goal
/// so repeated tasks skip LLM calls entirely.
///
/// Storage: SharedPreferences key `skill_memory_v1` (JSON list). Kept
/// deliberately simple — skills are small and few.
class SkillMemoryService {
  SkillMemoryService._();
  static final SkillMemoryService instance = SkillMemoryService._();

  static const _storageKey = 'skill_memory_v1';
  static const _maxSkills = 100;

  List<Skill>? _cache;

  Future<List<Skill>> _load() async {
    if (_cache != null) return _cache!;
    final prefs = await SharedPreferences.getInstance();
    final raw = await HaleySealedPrefs.read(prefs, _storageKey);
    if (raw == null && prefs.containsKey(_storageKey)) return const [];
    if (raw == null || raw.isEmpty) {
      _cache = [];
      return _cache!;
    }
    try {
      final decoded = jsonDecode(raw);
      _cache = decoded is List
          ? decoded
              .whereType<Map>()
              .map((e) => Skill.fromJson(e.map((k, v) => MapEntry('$k', v))))
              .toList()
          : <Skill>[];
    } catch (_) {
      _cache = <Skill>[];
    }
    return _cache!;
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final skills = _cache ?? const <Skill>[];
    if (!await HaleySealedPrefs.write(prefs,
      _storageKey,
      jsonEncode(skills.map((s) => s.toJson()).toList()),
    )) {
      _cache = null;
      throw StateError('Could not save encrypted skills');
    }
  }

  /// Reads the store from disk again (a test stands in for a restart of the app).
  @visibleForTesting
  void forgetCacheForTest() => _cache = null;

  Future<List<Skill>> all() async => List.unmodifiable(await _load());

  /// The stored skill for exactly this request ([Skill.keyFor]: the same text apart from its
  /// case and the mark speech puts at the very end). Nothing nearer than that is ever
  /// replayed. A request that differs by one word ("off" for "on", "30" for "10"), or by
  /// punctuation inside it (which can be part of a name), is a different request, and is
  /// planned and saved under its own words. A stale skill is not returned, and neither is
  /// anything when two saved skills share the key (skills saved by earlier builds under a
  /// looser rule): that is never settled by taking the first.
  Future<Skill?> findMatch(String goal) async {
    final key = Skill.keyFor(goal);
    if (key.isEmpty) return null;
    final same = [for (final s in await _load()) if (s.replayKey == key) s];
    if (same.length != 1 || same.single.stale) return null;
    return same.single;
  }

  /// Stores (or refreshes) the action sequence for [goal]. Terminal `done`
  /// steps are stripped since replay ends when the list is exhausted.
  Future<Skill> saveOrUpdate(String goal, List<TaskStep> steps, {Map<String, Object?>? direct}) async {
    final skills = await _load();
    final cleaned = steps
        .where((s) => s.action != TaskStep.actionDone && s.isSupported)
        .toList();
    final key = Skill.keyFor(goal);

    final existingIndex = skills.indexWhere((s) => s.replayKey == key);
    if (existingIndex >= 0) {
      final existing = skills[existingIndex];
      final updated = Skill(
        id: existing.id,
        goal: goal,
        steps: cleaned,
        direct: direct,
        successCount: existing.successCount,
        lastUsedAt: DateTime.now(),
        createdAt: existing.createdAt,
      );
      skills[existingIndex] = updated;
      await _persist();
      return updated;
    }

    final skill = Skill(goal: goal, steps: cleaned, direct: direct);
    skills.insert(0, skill);
    if (skills.length > _maxSkills) {
      skills.removeRange(_maxSkills, skills.length);
    }
    await _persist();
    return skill;
  }

  Future<void> markReplayOutcome(String skillId, {required bool success}) async {
    final skills = await _load();
    final index = skills.indexWhere((s) => s.id == skillId);
    if (index < 0) return;
    if (success) {
      skills[index].successCount += 1;
      skills[index].lastUsedAt = DateTime.now();
    } else {
      // A skill that failed to replay is likely stale (the app's screens changed). It is kept
      // and listed, not replayed again, and replaced when the goal is next learned.
      skills[index].stale = true;
    }
    await _persist();
  }

  Future<void> delete(String skillId) async {
    final skills = await _load();
    skills.removeWhere((s) => s.id == skillId);
    await _persist();
  }

  Future<void> clear() async {
    _cache = [];
    await _persist();
  }
}
