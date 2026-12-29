import 'package:uuid/uuid.dart';

import 'task_step.dart';

/// A memorized, previously successful action sequence for a goal
/// ("macro replay"). Stored locally by `SkillMemoryService` so identical or
/// very similar goals can be executed without calling the LLM again.
class Skill {
  static const _uuid = Uuid();

  final String id;

  /// Original natural-language goal that produced this skill.
  final String goal;

  /// Lowercased, whitespace-collapsed form, for display and ranking.
  final String normalizedGoal;

  /// What decides whether a request is this skill: see [keyFor].
  final String replayKey;

  /// The successful action sequence (without the terminal `done` step).
  final List<TaskStep> steps;

  /// How many times this skill replayed successfully.
  int successCount;

  DateTime lastUsedAt;
  final DateTime createdAt;

  /// Its last replay did not go through (the app's screens may have changed). A stale skill is
  /// kept and listed, never replayed, and replaced the next time the goal is learned.
  bool stale;

  /// What the steps achieved, when that was exactly one setting that has a direct route on
  /// this phone: {'setting': its route name, 'value': the value it ended at}. A replay then
  /// asks for that end state by the route first; the steps stay as the other way.
  final Map<String, Object?>? direct;

  Skill({
    String? id,
    required this.goal,
    required this.steps,
    this.successCount = 0,
    this.stale = false,
    this.direct,
    DateTime? lastUsedAt,
    DateTime? createdAt,
  })  : id = id ?? _uuid.v4(),
        normalizedGoal = normalize(goal),
        replayKey = keyFor(goal),
        lastUsedAt = lastUsedAt ?? DateTime.now(),
        createdAt = createdAt ?? DateTime.now();

  static String normalize(String input) =>
      // Speech adds a full stop or comma the owner never said: names match without them.
      input.toLowerCase().replaceAll(RegExp(r'[.,!?;:"]+(?=\s|$)'), ' ').trim().replaceAll(RegExp(r'\s+'), ' ');

  /// The key a saved skill is replayed by: the request letter for letter, apart from its
  /// case, the space around it and the full stop, question or exclamation mark that speech
  /// puts at its very end. Everything inside stays as it is (punctuation, spacing, quotes),
  /// because there it can be part of a name: "Mr. Brightside" and "Mr Brightside", or
  /// "Budget, Final" and "Budget Final", may be two different things.
  static String keyFor(String input) => input.trim().replaceFirst(RegExp(r'[.!?]+$'), '').trimRight().toLowerCase();

  static Set<String> _tokens(String normalized) => normalized
      .split(' ')
      .where((t) => t.length > 2)
      .toSet();

  /// Jaccard similarity between token sets of two normalized goals. A score for display or
  /// ranking only: it is never a reason to replay a skill (words of one or two letters such
  /// as "on", "off" and "10" do not count in it, so unlike requests can score as alike).
  static double similarity(String normalizedA, String normalizedB) {
    final a = _tokens(normalizedA);
    final b = _tokens(normalizedB);
    if (a.isEmpty || b.isEmpty) return 0;
    final intersection = a.intersection(b).length;
    final union = a.union(b).length;
    return union == 0 ? 0 : intersection / union;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'goal': goal,
        'steps': steps.map((s) => s.toJson()).toList(),
        'successCount': successCount,
        'lastUsedAt': lastUsedAt.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        if (stale) 'stale': true,
        if (direct != null) 'direct': direct,
      };

  factory Skill.fromJson(Map<String, dynamic> json) => Skill(
        id: json['id']?.toString(),
        goal: json['goal']?.toString() ?? '',
        steps: json['steps'] is List
            ? (json['steps'] as List)
                .whereType<Map>()
                .map((e) =>
                    TaskStep.fromJson(e.map((k, v) => MapEntry('$k', v))))
                .toList()
            : const [],
        successCount: json['successCount'] is int
            ? json['successCount'] as int
            : int.tryParse('${json['successCount']}') ?? 0,
        stale: json['stale'] == true,
        direct: json['direct'] is Map && (json['direct'] as Map)['setting'] is String && (json['direct'] as Map)['value'] != null
            ? {'setting': (json['direct'] as Map)['setting'], 'value': (json['direct'] as Map)['value']}
            : null,
        lastUsedAt: DateTime.tryParse(json['lastUsedAt']?.toString() ?? ''),
        createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
      );
}
