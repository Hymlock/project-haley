// Haley's learning layer, phase 1 (learning-layer plan v3, sections 8 and 9;
// owner approved Dec 9).
//
// What it does: when a route offers the owner a fixed set of choices (today: what "my photos",
// "my music", "my recordings", "my notes" and "my calendar" mean), the owner's explicit pick is
// remembered as a lesson, and next time the route uses it instead of asking. What it never does:
// - add anything to a model prompt (phase 1 has no planner hints);
// - learn from silence, retries or its own picks: only an explicit owner choice (consent scoped
//   to that turn and option) followed by the same route reporting success enables a lesson;
// - grant a permission or skip a confirmation: a lesson only names an option the route already
//   offers, and only low-risk fixed routes use it without asking; others get a suggestion;
// - show or use anything learned while the phone is locked;
// - bring back a forgotten lesson: Forget and Erase leave an erase mark, and a restored backup
//   or a late write older than the mark is dropped.
// Stored values are skill, argument and option ids only: no words, no labels, no vectors.
import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'haley_sealed_prefs.dart';

import 'haley_route_choice.dart';

/// One remembered choice: [skillId] + [argumentId] -> [optionId].
final class HaleyLesson {
  const HaleyLesson(this.skillId, this.argumentId, this.optionId,
      {required this.enabled, required this.legacy, required this.at});
  final String skillId, argumentId, optionId;

  /// False: only offered as a suggestion until the owner picks it again.
  final bool enabled;

  /// Imported from the older remembered meanings (never owner-confirmed under v3).
  final bool legacy;
  final DateTime at;

  String get key => '$skillId|$argumentId';

  Map<String, Object?> toJson() =>
      {'s': skillId, 'a': argumentId, 'o': optionId, 'on': enabled, 'l': legacy, 't': at.millisecondsSinceEpoch};

  static HaleyLesson? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = j['s'], a = j['a'], o = j['o'], t = j['t'];
    if (s is! String || a is! String || o is! String || t is! int) return null;
    if (!_id.hasMatch(s) || !_id.hasMatch(a) || !_id.hasMatch(o)) return null;
    return HaleyLesson(s, a, o,
        enabled: j['on'] == true, legacy: j['l'] == true, at: DateTime.fromMillisecondsSinceEpoch(t));
  }

  /// Ids only: lower-case letters, digits, dots and underscores. A label or free text never fits.
  static final _id = RegExp(r'^[a-z0-9_.]{1,64}$');
}

/// What a route should do with a remembered choice.
enum HaleyPickUse { none, use, suggest }

typedef HaleyPick = ({HaleyPickUse use, String? optionId});

enum HaleyForgetResult { forgotten, missing, failed }

/// What [HaleyExperience.observe] kept.
enum HaleyKept { none, suggestion, lesson }

final class HaleyExperience {
  HaleyExperience({Future<SharedPreferences> Function()? prefs, DateTime Function()? clock})
      : _prefs = prefs ?? SharedPreferences.getInstance,
        _clock = clock ?? DateTime.now;

  static final instance = HaleyExperience();

  /// The stored state: lessons, erase marks and the pause switch. Backed up as settings; a
  /// restore goes through [mergeRestored], never a plain overwrite.
  static const storeKey = 'haley_experience';

  /// Set for a card turn while the phone is locked: nothing learned is used or recorded.
  static const lockedZoneKey = #haleyExperienceLocked;
  /// The zone value is `true`, or a function read at each use, so a phone that locks in the middle
  /// of a turn stops learning at once.
  static bool get locked {
    final v = Zone.current[lockedZoneKey];
    return v == true || (v is bool Function() && v());
  }
  static bool get _locked => locked;

  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _clock;

  /// Consent waiting for its route's result: turn id -> (lesson key, option, when given).
  final _consent = <String, ({String key, String optionId, DateTime at})>{};
  final _observed = <String>{};

  /// Writes run one at a time, in order, so a late write can never land after a newer forget.
  Future<void> _queue = Future.value();

  /// Like [_serial], but an unreadable store gives [fallback] instead of an error.
  Future<T> _guarded<T>(T fallback, Future<T> Function() f) => _serial(() async {
        try {
          return await f();
        } on FormatException {
          return fallback;
        }
      });

  Future<T> _serial<T>(Future<T> Function() f) {
    final c = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        c.complete(await f());
      } on Object catch (e, s) {
        c.completeError(e, s);
      }
    });
    return c.future;
  }

  // ---------------------------------------------------------------------------- state

  /// Null when [raw] is there but cannot be read: its erase marks are unknown, so nothing may be
  /// written over it except Erase everything.
  static ({List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated})? _parseOrNull(String? raw) {
    if (raw == null) return _parse(null);
    // Every lesson and every erase mark must read back exactly; anything damaged makes the whole
    // store unreadable rather than an empty fence history.
    try {
      final j = jsonDecode(raw);
      if (j is! Map || j['v'] != 1) return null;
      final l = j['lessons'], e = j['erased'];
      if (l is! List || e is! Map) return null;
      if (l.any((x) => HaleyLesson.fromJson(x) == null)) return null;
      if (e.entries.any((x) => x.key is! String || x.value is! int)) return null;
      if (j['paused'] is! bool || j['migrated'] is! bool) return null;
    } on FormatException {
      return null;
    }
    return _parse(raw);
  }

  static ({List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated}) _parse(String? raw) {
    var lessons = <HaleyLesson>[];
    var erased = <String, int>{};
    var paused = false, migrated = false;
    if (raw != null) {
      try {
        final j = jsonDecode(raw);
        if (j is Map) {
          lessons = [
            for (final l in (j['lessons'] is List ? j['lessons'] as List : const []))
              if (HaleyLesson.fromJson(l) case final HaleyLesson x) x,
          ];
          final e = j['erased'];
          if (e is Map) {
            erased = {
              for (final x in e.entries)
                if (x.key is String && x.value is int) x.key as String: x.value as int,
            };
          }
          paused = j['paused'] == true;
          migrated = j['migrated'] == true;
        }
      } on FormatException {
        // A damaged store reads as empty; the erase marks it held are lost with it, so nothing
        // older can come back through it either (there is nothing left to come back).
      }
    }
    return (lessons: lessons, erased: erased, paused: paused, migrated: migrated);
  }

  static String _encode(List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated) => jsonEncode({
        'v': 1,
        'paused': paused,
        'migrated': migrated,
        'lessons': [for (final l in lessons) l.toJson()],
        'erased': erased,
      });

  /// A lesson as old as or older than its erase mark (or the erase-everything mark) is gone.
  static bool _erasedBy(HaleyLesson l, Map<String, int> erased) {
    final t = l.at.millisecondsSinceEpoch;
    return t <= (erased[l.key] ?? -1) || t <= (erased['*'] ?? -1);
  }

  Future<({List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated})> _read() async {
    final p = await _prefs();
    await p.reload();
    final raw = await HaleySealedPrefs.read(p, storeKey);
    if (raw == null && p.containsKey(storeKey)) throw const FormatException('learning store unreadable');
    final s = _parseOrNull(raw);
    if (s == null) throw const FormatException('learning store unreadable');
    return (
      lessons: [for (final l in s.lessons) if (!_erasedBy(l, s.erased)) l],
      erased: s.erased,
      paused: s.paused,
      migrated: s.migrated,
    );
  }

  /// Writes and reads back; false when the phone's storage did not take it.
  Future<bool> _write(List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated) async {
    final p = await _prefs();
    final raw = _encode(lessons, erased, paused, migrated);
    if (!await HaleySealedPrefs.write(p, storeKey, raw)) return false;
    await p.reload();
    return await HaleySealedPrefs.read(p, storeKey) == raw;
  }

  // ---------------------------------------------------------------------------- reading

  Future<List<HaleyLesson>> lessons() async {
    try {
      return (await _read()).lessons;
    } on FormatException {
      return const [];
    }
  }

  Future<bool> get paused async {
    try {
      return (await _read()).paused;
    } on FormatException {
      return true;
    }
  }

  /// What the route should do for [skillId]/[argumentId], given the options it offers now.
  /// [lowRisk]: a fixed, harmless choice (which app opens) that may be used without asking.
  Future<HaleyPick> pick(String skillId, String argumentId, List<String> liveOptions, {required bool lowRisk}) async {
    const none = (use: HaleyPickUse.none, optionId: null);
    if (_locked) return none;
    final ({List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated}) s;
    try {
      s = await _read();
    } on FormatException {
      return none;
    }
    // The phone may have locked while the store was read: checked again here.
    if (s.paused || _locked) return none;
    final l = s.lessons.where((l) => l.skillId == skillId && l.argumentId == argumentId).firstOrNull;
    // The option must still be one the route offers today (an app removed, a list changed).
    if (l == null || !liveOptions.contains(l.optionId)) return none;
    return (use: l.enabled && lowRisk ? HaleyPickUse.use : HaleyPickUse.suggest, optionId: l.optionId);
  }

  // ---------------------------------------------------------------------------- learning

  /// The owner explicitly chose [optionId] in turn [turnId] after being told it would be
  /// remembered. Nothing is stored yet: [observe] enables the lesson only when that same
  /// turn reports [HaleyChoiceOutcome.done].
  void consent(String turnId, String skillId, String argumentId, String optionId) {
    if (_locked) return;
    _consent[turnId] = (key: '$skillId|$argumentId', optionId: optionId, at: _clock());
  }

  /// The route's terminal result for [turnId]. Each turn counts once. Consent plus `done` for the
  /// same option keeps an enabled lesson. Consent plus `pending` or `unknown` (an Android handoff
  /// Haley cannot see finish) keeps only a switched-off suggestion ("..., like before?"). Any
  /// other outcome lets the consent lapse. Returns what was kept, honestly: none when the write
  /// did not reach storage.
  Future<HaleyKept> observe(String turnId, String skillId, String argumentId, String? optionId, HaleyChoiceOutcome outcome) {
    if (!_observed.add(turnId)) return Future.value(HaleyKept.none);
    if (_observed.length > 200) _observed.remove(_observed.first);
    final c = _consent.remove(turnId);
    if (c == null || _locked) return Future.value(HaleyKept.none);
    if (c.key != '$skillId|$argumentId' || c.optionId != optionId) return Future.value(HaleyKept.none);
    // Only confirmed success keeps anything; a handoff (pending, unknown) supports nothing and
    // leaves the choice already kept as it was (v3, round 5).
    if (outcome != HaleyChoiceOutcome.done) return Future.value(HaleyKept.none);
    const enabled = true;
    return _guarded(HaleyKept.none, () async {
      final s = await _read();
      if (s.paused || _locked) return HaleyKept.none;
      // A forget that came after this consent wins (the delayed-save case).
      final mark = s.erased[c.key] ?? -1, all = s.erased['*'] ?? -1;
      final last = mark > all ? mark : all;
      if (c.at.millisecondsSinceEpoch <= last) return HaleyKept.none;
      final now = _clock();
      final at = now.millisecondsSinceEpoch <= last ? DateTime.fromMillisecondsSinceEpoch(last + 1) : now;
      final keep = [for (final l in s.lessons) if (l.key != c.key) l];
      final ok = await _write([...keep, HaleyLesson(skillId, argumentId, c.optionId, enabled: enabled, legacy: false, at: at)],
          s.erased, s.paused, s.migrated);
      return ok ? HaleyKept.lesson : HaleyKept.none;
    });
  }

  /// The owner corrected the choice shown to them: the matching lesson is off at once (a new
  /// lesson needs its own consent and success).
  Future<void> corrected(String skillId, String argumentId, String shownOptionId) => _locked
      ? Future.value()
      : _guarded(null, () async {
        final s = await _read();
        if (_locked) return;
        final key = '$skillId|$argumentId';
        if (!s.lessons.any((l) => l.key == key && l.optionId == shownOptionId)) return;
        await _write([for (final l in s.lessons) if (!(l.key == key && l.optionId == shownOptionId)) l], s.erased, s.paused,
            s.migrated);
      });

  // ---------------------------------------------------------------------------- forgetting

  /// Forgets one lesson and any consent still waiting for it. Says honestly when storage refused.
  Future<HaleyForgetResult> forget(String skillId, String argumentId) {
    final key = '$skillId|$argumentId';
    if (_locked) return Future.value(HaleyForgetResult.failed);
    _consent.removeWhere((_, c) => c.key == key);
    return _guarded(HaleyForgetResult.failed, () async {
      final s = await _read();
      if (_locked) return HaleyForgetResult.failed;
      final had = s.lessons.any((l) => l.key == key);
      final erased = {...s.erased, key: _boundary(s, key)};
      final ok = await _write([for (final l in s.lessons) if (l.key != key) l], erased, s.paused, s.migrated);
      if (!ok) return HaleyForgetResult.failed;
      return had ? HaleyForgetResult.forgotten : HaleyForgetResult.missing;
    });
  }

  /// Erase everything learned. False when storage refused (nothing is claimed).
  Future<bool> eraseAll() {
    _consent.clear();
    return _serial(() async {
      // Erase everything may replace an unreadable store: it needs no older marks.
      ({List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated})? s;
      try {
        s = await _read();
      } on FormatException {
        s = null;
      }
      return _write(const [], {'*': s == null ? _clock().millisecondsSinceEpoch : _boundary(s, null)}, s?.paused ?? false,
          s?.migrated ?? false);
    });
  }

  /// An erase mark never earlier than any mark or lesson it must cover, even if the clock went back.
  int _boundary(({List<HaleyLesson> lessons, Map<String, int> erased, bool paused, bool migrated}) s, String? key) {
    var t = _clock().millisecondsSinceEpoch;
    for (final v in s.erased.values) {
      if (v >= t) t = v + 1;
    }
    for (final l in s.lessons) {
      if ((key == null || l.key == key) && l.at.millisecondsSinceEpoch >= t) t = l.at.millisecondsSinceEpoch + 1;
    }
    return t;
  }

  /// Pause stops learning and using lessons; it erases nothing.
  Future<bool> setPaused(bool on) {
    if (on) _consent.clear();
    return _guarded(false, () async {
      final s = await _read();
      return _write(s.lessons, s.erased, on, s.migrated);
    });
  }

  // ---------------------------------------------------------------------------- migration and restore

  /// One-time import of older remembered choices, each as a DISABLED suggestion (they were kept
  /// without a separate Remember). [legacy] maps argument id -> option id. Returns true once the
  /// import is sealed (written and read back); only then may the caller retire the old values.
  Future<bool> importLegacy(String skillId, Map<String, String> legacy) => _locked
      ? Future.value(false)
      : _guarded(false, () async {
        final s = await _read();
        if (s.migrated) return true;
        if (s.paused || _locked) return false;
        final now = _clock();
        final have = {for (final l in s.lessons) l.key};
        final add = [
          for (final e in legacy.entries)
            if (!have.contains('$skillId|${e.key}'))
              HaleyLesson(skillId, e.key, e.value, enabled: false, legacy: true, at: now),
        ];
        // An erase mark newer than the import time cannot exist yet; older marks stay in force.
        final kept = [for (final l in add) if (HaleyLesson.fromJson(l.toJson()) != null && !_erasedBy(l, s.erased)) l];
        return _write([...s.lessons, ...kept], s.erased, s.paused, true);
      });

  /// Restores a backup's learning state through the same ordered writer, and confirms it was
  /// stored. False (nothing changed) when the store here cannot be read: its erase marks are
  /// unknown, so an older backup might bring back something forgotten.
  Future<bool> restore(String restored) => _serial(() async {
        final p = await _prefs();
        await p.reload();
        final current = await HaleySealedPrefs.read(p, storeKey);
        if (current == null && p.containsKey(storeKey)) return false;
        if (current != null && _parseOrNull(current) == null) return false;
        final merged = mergeRestored(current, restored);
        if (!await HaleySealedPrefs.write(p, storeKey, merged)) return false;
        await p.reload();
        return await HaleySealedPrefs.read(p, storeKey) == merged;
      });

  /// A backup is being restored over this key: restored lessons erased since (by key or by
  /// erase-everything) are dropped, erase marks are joined (newest wins), a lesson already here
  /// wins over the backup's, restored lessons are never switched on by the restore, and the
  /// pause switch stays as it is now.
  static String mergeRestored(String? current, String restored) {
    final now = _parse(current), old = _parse(restored);
    final erased = {...old.erased};
    for (final e in now.erased.entries) {
      if ((erased[e.key] ?? -1) < e.value) erased[e.key] = e.value;
    }
    final have = {for (final l in now.lessons) l.key};
    final lessons = [
      for (final l in now.lessons) if (!_erasedBy(l, erased)) l,
      for (final l in old.lessons)
        if (!have.contains(l.key) && !_erasedBy(l, erased))
          HaleyLesson(l.skillId, l.argumentId, l.optionId, enabled: false, legacy: l.legacy, at: l.at),
    ];
    return _encode(lessons, erased, now.paused, now.migrated || old.migrated);
  }
}
