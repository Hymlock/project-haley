import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_approvals.dart';
import 'haley_internet_offer.dart';
import 'haley_memory.dart';
import 'owner_memory.dart';
import 'personality_service.dart';
import 'haley_questions.dart';

/// One short line Haley learned about how the owner likes to be spoken to. [key] names
/// what the line is about ("length", "name", "pattern:topics"), so a newer line on the
/// same subject replaces the older one instead of piling up next to it.
@immutable
class LearnedLine {
  const LearnedLine(this.key, this.text, this.at);
  final String key;
  final String text;
  final DateTime at;

  Map<String, Object> toJson() => {'k': key, 't': text, 'at': at.toIso8601String()};
  static LearnedLine? fromJson(Object? j) {
    if (j is! Map) return null;
    final k = j['k'], t = j['t'], at = DateTime.tryParse('${j['at']}');
    if (k is! String || t is! String || at == null) return null;
    return LearnedLine(k, t, at);
  }
}

/// One saved state of the personality notes: when it was saved and what that save changed.
@immutable
class PersonalityVersion {
  const PersonalityVersion(this.lines, this.at, this.change);
  final List<LearnedLine> lines;

  /// Null for a version saved before versions had dates.
  final DateTime? at;
  final String change;

  Map<String, Object?> toJson() =>
      {'at': at?.toIso8601String(), 'c': change, 'l': [for (final x in lines) x.toJson()]};
  static PersonalityVersion? fromJson(Object? j) {
    if (j is! Map || j['l'] is! List) return null;
    return PersonalityVersion([for (final x in j['l'] as List) ?LearnedLine.fromJson(x)],
        DateTime.tryParse('${j['at']}'), '${j['c'] ?? ''}');
  }
}

/// What one self-evolve run would do: the lines it adds, the older lines it folds away
/// (replaced by a newer line on the same subject, or archived to stay under the budget),
/// and the whole list after saving.
@immutable
class GrowthProposal {
  const GrowthProposal(this.added, this.folded, this.result);
  final List<LearnedLine> added;
  final List<LearnedLine> folded;
  final List<LearnedLine> result;
  bool get isEmpty => added.isEmpty && folded.isEmpty;

  /// The read-back, spoken or shown, before the owner's yes.
  String get readBack {
    if (isEmpty) return 'Nothing new to add since last time, so your notes stay as they are.';
    final sb = StringBuffer();
    if (added.isNotEmpty) {
      sb.write('I would add ${added.length} line${added.length == 1 ? '' : 's'} to my personality notes: ');
      sb.write(added.map((l) => l.text).join(' '));
      sb.write(' ');
    }
    if (folded.isNotEmpty) {
      sb.write('To keep the notes short, ${folded.length} older line${folded.length == 1 ? '' : 's'} '
          'would be replaced or archived. Nothing is lost; you can undo it. ');
    }
    sb.write('Your own edits stay. Save this?');
    return sb.toString();
  }
}

/// Self-evolve that grows (owner, Dec 6: "it's called self-evolve, not self-overwrite").
///
/// * Adds, never overwrites: the owner's own SOUL/USER/AGENT notes are not touched. Learned
///   lines live in their own short list, added to the owner notes in the model's prompt.
/// * Learns with the owner's switches on (both on by default, each can be turned off): what the owner tells
///   Haley directly ("shorter please", "call me Sam", "I prefer…"), and, separately, plain
///   counts from everyday conversation (how long requests are, which topics, what time of
///   day). No chat text is kept for the patterns, only the counts.
/// * Remembered facts ("remember my car is blue") stay in the encrypted owner memory and are
///   never copied here.
/// * Every run is read back and saved only after a yes; the last [historyLimit] versions
///   are kept for "undo last evolve".
/// * Consolidation: a newer line on the same subject replaces the older one; past
///   [budgetChars] the oldest lines move to an archive the model never sees.
/// * Storage: the approved lines, undo copies and archive live in Haley's encrypted owner
///   memory (its personality section, apart from the facts). Suggestions waiting for a run
///   stay in RAM only, like the owner memory's own suggestions. Only the pattern counts and
///   the two switches are in plain settings, and they hold no words.
class HaleyPersonalityGrowth extends ChangeNotifier {
  HaleyPersonalityGrowth._({DateTime Function()? clock, Future<OwnerMemory?> Function()? openMemory})
      : _clock = clock ?? DateTime.now,
        _openMemory = openMemory ?? _openSealed;
  static final HaleyPersonalityGrowth instance = HaleyPersonalityGrowth._();

  @visibleForTesting
  factory HaleyPersonalityGrowth.forTest({DateTime Function()? clock, Future<OwnerMemory?> Function()? openMemory}) =>
      HaleyPersonalityGrowth._(clock: clock, openMemory: openMemory);

  // The same encrypted store the memory hub uses (one store, opened once).
  static Future<OwnerMemory?> _openSealed() => HaleyMemory.instance.memory();

  static const budgetChars = 700; // about 175 tokens: small enough for the on-phone model
  static const historyLimit = 10;
  static const archiveLimit = 200;
  static const minTurnsForPatterns = 20;

  static const _learnKey = 'growth_learn_told_v1';
  static const _watchKey = 'growth_learn_patterns_v1';
  static const _tallyKey = 'growth_tally_v1';

  final DateTime Function() _clock;
  Future<OwnerMemory?> Function() _openMemory;

  /// Test seam: points the shared instance at a test store and reloads.
  @visibleForTesting
  void useMemoryForTest(Future<OwnerMemory?> Function() open) {
    _openMemory = open;
    _ready = false;
    _memory = null;
    _lines = [];
    _queue = [];
    _versions = [];
    _archive = [];
    _pending = null;
  }
  OwnerMemory? _memory;
  bool _ready = false;
  bool _learnTold = false;
  bool _learnPatterns = false;
  List<LearnedLine> _lines = [];
  List<LearnedLine> _queue = [];
  /// Saved states, oldest first; the last one is the current notes.
  List<PersonalityVersion> _versions = [];
  List<LearnedLine> _archive = [];
  Map<String, dynamic> _tally = {};
  String? _toneSeen;
  GrowthProposal? _pending;
  DateTime? _pendingAt;

  bool get learnFromWhatYouTellMe => _learnTold;
  bool get learnFromPatterns => _learnPatterns;
  List<LearnedLine> get lines => List.unmodifiable(_lines);
  List<LearnedLine> get archive => List.unmodifiable(_archive);
  bool get canUndo => _versions.length >= 2;

  /// Saved versions, newest first; the first is the current one.
  List<PersonalityVersion> get versions => List.unmodifiable(_versions.reversed);
  bool get hasMemory => _memory != null;
  int get usedChars => _lines.fold(0, (n, l) => n + l.text.length + 3);

  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    final p = await SharedPreferences.getInstance();
    // On by default (owner, Dec 6: "memory should be on by default"); each can be turned off.
    _learnTold = p.getBool(_learnKey) ?? true;
    _learnPatterns = p.getBool(_watchKey) ?? true;
    final t = p.getString(_tallyKey);
    _tally = t == null ? {} : Map<String, dynamic>.from(jsonDecode(t) as Map);
    _memory = await _openMemory();
    _readStyle();
    if (!OwnerMemory.forgottenListeners.contains(_onForgotten)) OwnerMemory.forgottenListeners.add(_onForgotten);
    notifyListeners();
  }

  /// The two switches, read again from storage.
  Future<void> refresh() {
    _ready = false;
    return init();
  }

  /// Something was erased from memory (maybe by another window): read the notes again.
  void _onForgotten(String _) => unawaited(reload());

  /// Reads the approved lines again (another window or device may have changed them).
  Future<void> reload() async {
    await init();
    if (await _memory?.refresh() ?? false) _readStyle();
    notifyListeners();
  }

  void _readStyle() {
    final st = _memory?.layers ?? const {};
    _lines = _fromList(st['lines']);
    _archive = _fromList(st['archive']);
    final saved = st['versions'];
    _versions = saved is List
        ? [for (final v in saved) ?PersonalityVersion.fromJson(v)]
        : [
            // Older notes kept undo copies without dates.
            for (final v in (st['history'] is List ? st['history'] as List : const []))
              PersonalityVersion(_fromList(v), null, 'Earlier version'),
          ];
    if (_versions.isEmpty || !_same(_versions.last.lines, _lines)) {
      _versions.add(PersonalityVersion(_lines, null, _versions.isEmpty ? 'Starting point' : 'Changed elsewhere'));
    }
    _toneSeen = st['tone'] is String ? st['tone'] as String : null;
  }

  static bool _same(List<LearnedLine> a, List<LearnedLine> b) =>
      a.length == b.length && [for (var i = 0; i < a.length; i++) a[i].text == b[i].text].every((x) => x);

  static List<LearnedLine> _fromList(Object? v) => [if (v is List) for (final j in v) ?LearnedLine.fromJson(j)];
  static List<Map<String, Object>> _toList(List<LearnedLine> l) => [for (final x in l) x.toJson()];

  /// Saves the approved section to the encrypted memory. Null when saved.
  /// [change] says what this save did; it becomes a new version. [versions] replaces the
  /// whole list instead (undo, clear, forget).
  Future<String?> _commit({
    required List<LearnedLine> lines,
    String? change,
    List<PersonalityVersion>? versions,
    required List<LearnedLine> archive,
    required String? tone,
  }) async {
    final m = _memory;
    if (m == null) return 'My encrypted memory is not available here, so nothing changed.';
    var all = versions ?? [..._versions, PersonalityVersion(lines, _clock(), change ?? 'Changed')];
    if (all.length > historyLimit + 1) all = all.sublist(all.length - historyLimit - 1);
    final err = await m.commitLayers(
        (cur) => {
              ...Map.of(cur)
                ..removeWhere((k, _) => const {'lines', 'history', 'versions', 'archive', 'tone'}.contains(k)),
              if (lines.isNotEmpty) 'lines': _toList(lines),
              if (all.length > 1 || lines.isNotEmpty) 'versions': [for (final v in all) v.toJson()],
              if (archive.isNotEmpty) 'archive': _toList(archive),
              'tone': ?tone,
            },
        MemorySource.ownerVoice);
    if (err == null) _readStyle();
    notifyListeners();
    return err;
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_learnKey, _learnTold);
    await p.setBool(_watchKey, _learnPatterns);
    await p.setString(_tallyKey, jsonEncode(_tally));
    notifyListeners();
  }

  Future<void> setLearnFromWhatYouTellMe(bool on) async {
    await init();
    _learnTold = on;
    if (!on) _queue = [];
    await _save();
  }

  Future<void> setLearnFromPatterns(bool on) async {
    await init();
    _learnPatterns = on;
    if (!on) _tally = {};
    await _save();
  }

  // ---------------------------------------------------------------------------
  // Noticing (only with the switches on)
  // ---------------------------------------------------------------------------

  static final _cues = <(RegExp, String, String Function(Match))>[
    (RegExp(r"\b(?:be |keep it |keep (?:your )?(?:answers|replies) )?(?:shorter|briefer|more brief|more concise|less wordy)\b|\btoo (?:long|wordy)\b|\btalk less\b"),
        'length', (_) => 'Keep replies short.'),
    (RegExp(r"\b(?:more detail(?:ed)?|longer answers|too short|explain more)\b"),
        'length', (_) => 'Give fuller, more detailed replies.'),
    (RegExp(r"\b(?:be more formal|too casual|less casual)\b"), 'formality', (_) => 'Speak more formally.'),
    (RegExp(r"\b(?:be more casual|less formal|too formal|more relaxed)\b"), 'formality', (_) => 'Speak more casually.'),
    (RegExp(r"\b(?:stop joking|no (?:more )?jokes|fewer jokes|less jokes|be (?:more )?serious)\b"), 'humour', (_) => 'Keep jokes out.'),
    (RegExp(r"\b(?:be funnier|more jokes|joke more)\b"), 'humour', (_) => 'Joke a bit more.'),
    (RegExp(r"\b(?:speak|talk) (?:more )?slow(?:er|ly)\b|\btoo fast\b"), 'pace', (_) => 'Speak slowly.'),
    (RegExp(r"\b(?:speak|talk) (?:more )?(?:faster|quicker)\b|\btoo slow\b"), 'pace', (_) => 'Speak faster.'),
    (RegExp(r"^(?:please )?(?:don'?t|do not|stop|never) call(?:ing)? me ([a-z][a-z' -]{0,24})$"),
        'name.not', (m) => 'Never call the owner "${m[1]!.trim()}".'),
    (RegExp(r"^(?:please )?(?:just )?call me ([a-z][a-z' -]{0,24})$"),
        'name', (m) => 'Call the owner "${_title(m[1]!.trim())}".'),
    (RegExp(r"^i (?:prefer|like it when you|don'?t like it when you|hate it when you|want you to (?:always|never)) .{3,90}$"),
        'pref', (m) => 'The owner said: "${m[0]}".'),
  ];

  static final _evolve = RegExp(
      r"^(?:please |hey haley,? )?(?:self[- ]?evolve|evolve (?:context|yourself|memory|your personality)|run self[- ]?evolution|hermes evolution|"
      r"update your protocols|grow your personality(?: notes)?|update your personality(?: notes)?|what have you learned about me)[.!?]?$");
  static final _undo = RegExp(r"^(?:please )?undo (?:the )?(?:last |self[- ]?)?(?:evolve|evolution|personality change)[.!?]?$");

  static bool isEvolvePhrase(String lower) => _evolve.hasMatch(lower.trim());
  static bool isUndoPhrase(String lower) => _undo.hasMatch(lower.trim());

  static String _title(String s) => s.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');

  /// The line the owner's own words ask for, or null. Numbers, addresses and long text are
  /// never kept (they could be a PIN, a phone number or a message).
  static LearnedLine? cueFrom(String said, DateTime at) {
    final t = said.trim().toLowerCase().replaceAll(RegExp(r"[.!?]+$"), '').replaceAll(RegExp(r'\s+'), ' ');
    if (t.isEmpty || t.length > 120 || RegExp(r'\d{3,}|@|https?:').hasMatch(t)) return null;
    for (final (re, key, make) in _cues) {
      final m = re.firstMatch(t);
      if (m == null) continue;
      final k = key == 'pref' ? 'pref:${t.split(' ').skip(1).take(4).join(' ')}' : key;
      return LearnedLine(k, make(m), at);
    }
    return null;
  }

  static const topics = <String, List<String>>{
    'music': ['play', 'song', 'music', 'playlist', 'album'],
    'weather': ['weather', 'forecast', 'rain', 'temperature'],
    'timers and alarms': ['timer', 'alarm', 'remind'],
    'the calendar': ['calendar', 'meeting', 'appointment', 'schedule'],
    'messages and calls': ['text', 'message', 'call', 'sms'],
    'news': ['news', 'headlines'],
    'the smart home': ['lights', 'thermostat', 'lock', 'home assistant'],
    'notes': ['note', 'notes', 'list'],
    'translation': ['translate', 'translation'],
    'coding': ['code', 'coding', 'program', 'script', 'function'],
    'directions': ['directions', 'navigate', 'route', 'traffic'],
  };

  /// Called with each thing the owner says. Does nothing while both switches are off.
  Future<void> observe(String said) async {
    await init();
    if (!_learnTold && !_learnPatterns) return;
    final now = _clock();
    if (_learnTold) {
      final cue = cueFrom(said, now);
      if (cue != null) _queue = [..._queue.where((l) => l.key != cue.key), cue];
    }
    if (!_learnPatterns) return;
    final words = said.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return;
    _tally['turns'] = ((_tally['turns'] as num?) ?? 0) + 1;
    if (words.length <= 6) _tally['short'] = ((_tally['short'] as num?) ?? 0) + 1;
    final hours = Map<String, dynamic>.from((_tally['hours'] as Map?) ?? {});
    final block = _block(now.hour);
    hours[block] = ((hours[block] as num?) ?? 0) + 1;
    _tally['hours'] = hours;
    final lower = ' ${said.toLowerCase()} ';
    final seen = Map<String, dynamic>.from((_tally['topics'] as Map?) ?? {});
    for (final e in topics.entries) {
      if (e.value.any((w) => RegExp(r'\b' + RegExp.escape(w) + r'\b').hasMatch(lower))) {
        seen[e.key] = ((seen[e.key] as num?) ?? 0) + 1;
      }
    }
    _tally['topics'] = seen;
    await _save();
  }

  static String _block(int h) => h >= 5 && h < 11
      ? 'morning'
      : h >= 11 && h < 17
          ? 'afternoon'
          : h >= 17 && h < 23
              ? 'evening'
              : 'night';

  List<LearnedLine> _patternLines(DateTime now) {
    final turns = (_tally['turns'] as num?)?.toInt() ?? 0;
    if (turns < minTurnsForPatterns) return const [];
    final out = <LearnedLine>[];
    final short = (_tally['short'] as num?)?.toInt() ?? 0;
    if (short / turns >= 0.7) {
      out.add(LearnedLine('pattern:style', 'The owner mostly speaks in short commands.', now));
    }
    final seen = Map<String, dynamic>.from((_tally['topics'] as Map?) ?? {})
      ..removeWhere((_, v) => (v as num) < 5);
    if (seen.isNotEmpty) {
      final top = (seen.entries.toList()..sort((a, b) => (b.value as num).compareTo(a.value as num)))
          .take(3)
          .map((e) => e.key)
          .toList();
      final list = top.length == 1 ? top.first : '${top.sublist(0, top.length - 1).join(', ')} and ${top.last}';
      out.add(LearnedLine('pattern:topics', 'The owner often asks about $list.', now));
    }
    final hours = Map<String, dynamic>.from((_tally['hours'] as Map?) ?? {});
    for (final e in hours.entries) {
      if ((e.value as num) / turns >= 0.6) {
        out.add(LearnedLine('pattern:time', 'The owner talks to me mostly in the ${e.key}.', now));
      }
    }
    return out;
  }

  static String toneLine(PersonalityService p) =>
      'Tone settings: ${p.formality.name} formality, ${p.humor.name} humour, '
      'emotional sensing ${p.emotionalAwarenessEnabled ? 'on' : 'off'}.';

  // ---------------------------------------------------------------------------
  // Proposing, consolidating, saving
  // ---------------------------------------------------------------------------

  /// What a run would add and fold. Changes nothing.
  Future<GrowthProposal> propose({String? tone}) async {
    await init();
    final now = _clock();
    final candidates = <LearnedLine>[
      ..._queue,
      if (tone != null && tone != _toneSeen) LearnedLine('tone', tone, now),
      ..._patternLines(now),
    ];
    return consolidate(_lines, candidates);
  }

  /// Newer lines replace older lines on the same subject; repeats are dropped; past
  /// [budgetChars] the oldest lines are folded into the archive.
  static GrowthProposal consolidate(List<LearnedLine> current, List<LearnedLine> candidates) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), '').trim();
    final result = [...current];
    final added = <LearnedLine>[];
    final folded = <LearnedLine>[];
    for (final c in candidates) {
      final same = result.where((l) => l.key == c.key || norm(l.text) == norm(c.text)).toList();
      if (same.any((l) => norm(l.text) == norm(c.text))) continue; // already there
      for (final old in same) {
        result.remove(old);
        folded.add(old);
      }
      result.add(c);
      added.add(c);
    }
    int size() => result.fold(0, (n, l) => n + l.text.length + 3);
    while (size() > budgetChars && result.length > 1) {
      folded.add(result.removeAt(0));
    }
    return GrowthProposal(added, folded, result);
  }

  /// Asks before a run: returns the read-back. A yes on the next turn goes to [answer].
  Future<String> ask() async {
    await reload();
    if (_memory == null) return 'My encrypted memory is not available here, so I can not keep personality notes.';
    // Tone settings already reach the prompt from PersonalityService; repeating them here
    // would be the kind of duplicate memory hygiene removes.
    final p = await propose();
    if (p.isEmpty) return p.readBack;
    if (HaleyApprovals.instance.isAlways('personality.evolve')) {
      return await apply(p) ??
          'Added: ${p.added.map((l) => l.text).join(' ')} Say undo last evolve to take it back.';
    }
    _pending = p;
    _pendingAt = _clock();
    return HaleyQuestions.instance.ask('personality', p.readBack,
        waiting: () => awaitingAnswer, drop: () => _pending = null, always: 'personality.evolve', keeps: true);
  }

  /// True while a read-back from [ask] waits for the owner's answer.
  bool get awaitingAnswer =>
      _pending != null && _pendingAt != null && _clock().difference(_pendingAt!) <= const Duration(minutes: 2);

  /// The owner's answer to [ask], or null when [said] is not an answer (the offer is dropped).
  /// The visible proposal at admission, not a newer proposal found later.
  Object? get approvalAtSubmission => awaitingAnswer ? _pending : null;

  Future<String?> answerSubmitted(String said, Object? expected) async {
    if (expected == null || !identical(expected, approvalAtSubmission)) return null;
    return answer(said);
  }

  Future<String?> answer(String said) async {
    final p = _pending;
    final waiting = awaitingAnswer;
    _pending = null;
    _pendingAt = null;
    if (p == null || !waiting) return null;
    if (HaleyInternetOffer.isNo(said)) return 'Okay, nothing changed.';
    final dontAsk = await HaleyApprovals.instance.rememberFromAnswer('personality.evolve', said);
    if (!dontAsk && !HaleyInternetOffer.isYes(said)) return null;
    return await apply(p) ??
        (dontAsk ? 'Saved. From now on I will add lines without asking.' : 'Saved. Say undo last evolve to take it back.');
  }

  /// Saves [p] (after the owner's yes). Null when saved, otherwise what to say.
  Future<String?> apply(GrowthProposal p) async {
    await init();
    var archive = [..._archive, ...p.folded];
    if (archive.length > archiveLimit) archive = archive.sublist(archive.length - archiveLimit);
    final tone = p.added.where((l) => l.key == 'tone');
    final err = await _commit(
        lines: p.result,
        change: describe(p),
        archive: archive,
        tone: tone.isEmpty ? _toneSeen : tone.last.text);
    if (err == null) _queue = _queue.where((q) => !p.added.contains(q)).toList();
    return err;
  }

  /// Puts the notes back as they were before the last change. Says what happened.
  Future<String> undo() async {
    await reload();
    if (_versions.length < 2) return 'There is nothing to undo.';
    final back = _versions.sublist(0, _versions.length - 1);
    final err = await _commit(lines: back.last.lines, versions: back, archive: _archive, tone: _toneSeen);
    return err ?? 'Done. My personality notes are back to how they were.';
  }

  /// What a self-evolve save changes, in a few words for the version list.
  static String describe(GrowthProposal p) {
    String clip(String t) => t.length > 60 ? '${t.substring(0, 57)}...' : t;
    final parts = [
      if (p.added.isNotEmpty) 'Added: ${p.added.map((l) => clip(l.text)).join('; ')}',
      if (p.folded.isNotEmpty) 'Folded away: ${p.folded.map((l) => clip(l.text)).join('; ')}',
    ];
    return parts.isEmpty ? 'No change' : parts.join('. ');
  }

  static String when(DateTime? at, DateTime now) {
    if (at == null) return 'an earlier date';
    final d = DateTime(at.year, at.month, at.day), today = DateTime(now.year, now.month, now.day);
    final days = today.difference(d).inDays;
    final time = '${at.hour % 12 == 0 ? 12 : at.hour % 12}:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'AM' : 'PM'}';
    if (days == 0) return 'today at $time';
    if (days == 1) return 'yesterday at $time';
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
      'October', 'November', 'December'];
    return '${months[at.month - 1]} ${at.day} at $time';
  }

  /// Goes back to an older version, counted newest first (1 = the one before now). The
  /// restore is saved as a new version, so it can be undone too. Says what happened.
  Future<String> restore(int back) async {
    await reload();
    final i = _versions.length - 1 - back;
    if (back < 1 || i < 0) {
      return _versions.length < 2
          ? 'There are no older versions yet.'
          : 'I only have ${_versions.length - 1} older version${_versions.length == 2 ? '' : 's'}.';
    }
    final v = _versions[i];
    final err = await _commit(
        lines: v.lines, change: 'Went back to the version from ${when(v.at, _clock())}', archive: _archive, tone: _toneSeen);
    return err ?? 'Done. My personality notes are back to the version from ${when(v.at, _clock())}.';
  }

  static const _numbers = {'one': 1, 'a': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7,
    'eight': 8, 'nine': 9, 'ten': 10};
  static final _goBack = RegExp(
      r"^(?:please )?(?:go back|undo|roll back|revert)(?: my personality(?: notes)?)? (one|a|two|three|four|five|six|seven|eight|nine|ten|\d+) (?:personality versions?|versions?|evolves?|evolutions?|steps?|changes?)(?: of (?:my|your) personality)?[.!?]?$");
  static final _undoDay = RegExp(
      r"^(?:please )?undo (yesterday|today)'?s? (?:self[- ]?)?(?:evolve|evolution|personality changes?)s?[.!?]?$");
  static final _list = RegExp(
      r"^(?:show|read|list|what are|what's in)(?: me)? (?:the |my |your )?(?:personality version history|personality versions|personality history)[.!?]?$");

  static bool _aboutPersonality(String t) => t.contains('personality') || t.contains('evol');

  static bool isVersionPhrase(String lower) {
    final t = lower.trim();
    // "go back two versions" alone belongs to the code workspace; this one names the personality.
    return (_goBack.hasMatch(t) && _aboutPersonality(t)) || _undoDay.hasMatch(t) || _list.hasMatch(t);
  }

  /// "go back two personality versions", "undo yesterday's evolve", "show the personality versions".
  Future<String?> handleVersionVoice(String lower) async {
    final t = lower.trim();
    final g = _aboutPersonality(t) ? _goBack.firstMatch(t) : null;
    if (g != null) return restore(_numbers[g[1]] ?? int.tryParse(g[1]!) ?? 1);
    final d = _undoDay.firstMatch(t);
    if (d != null) {
      await reload();
      final now = _clock();
      final day = DateTime(now.year, now.month, now.day).subtract(Duration(days: d[1] == 'yesterday' ? 1 : 0));
      bool on(DateTime? at) => at != null && at.year == day.year && at.month == day.month && at.day == day.day;
      final first = _versions.indexWhere((v) => on(v.at));
      if (first < 1) return 'I did not change my personality notes ${d[1]}.';
      return restore(_versions.length - first);
    }
    if (_list.hasMatch(t)) {
      await reload();
      if (_versions.length < 2) return 'There is only the current version so far.';
      final now = _clock();
      final shown = _versions.reversed.take(5).toList();
      return [
        'I keep ${_versions.length} versions. Newest first:',
        for (var i = 0; i < shown.length; i++)
          '${i == 0 ? 'Now' : '$i back'}, from ${when(shown[i].at, now)}: ${shown[i].change}.',
        'Say "go back two personality versions" to restore one.',
      ].join(' ');
    }
    return null;
  }

  /// Deletes one line the owner picked. Undoable. Null when done.
  Future<String?> remove(LearnedLine line) async {
    await reload();
    return _commit(
        lines: _lines.where((l) => !(l.key == line.key && l.text == line.text)).toList(),
        change: 'Removed: ${line.text}',
        archive: _archive,
        tone: _toneSeen);
  }

  /// Deletes every learned line, undo copy and archived line, plus waiting suggestions and
  /// counts. Remembered facts are not touched. Null when done.
  Future<String?> clearAll() async {
    await init();
    _queue = [];
    _tally = {};
    _pending = null;
    await _save();
    return _commit(lines: const [], versions: const [], archive: const [], tone: null);
  }

  /// Every line, in every saved version and the archive, whose words match [test].
  List<String> find(bool Function(String text) test) => {
        for (final v in _versions)
          for (final l in v.lines)
            if (test(l.text)) l.text,
        for (final l in _archive)
          if (test(l.text)) l.text,
        for (final l in _queue)
          if (test(l.text)) l.text,
      }.toList();

  /// Forget means forget: removes matching lines from the notes, every saved version, the
  /// archive and the waiting suggestions, so going back to an old version never brings them
  /// back. Null when done.
  Future<String?> scrub(bool Function(String text) test) async {
    await reload();
    _queue = _queue.where((l) => !test(l.text)).toList();
    List<LearnedLine> keep(List<LearnedLine> l) => l.where((x) => !test(x.text)).toList();
    final versions = [for (final v in _versions) PersonalityVersion(keep(v.lines), v.at, test(v.change) ? 'Changed (forgotten item removed)' : v.change)];
    return _commit(lines: keep(_lines), versions: versions, archive: keep(_archive), tone: _toneSeen);
  }

  /// The compact list the model sees (the archive never goes to the model).
  String promptBlock() => _lines.isEmpty
      ? ''
      : '## Learned from the owner (with the owner\'s yes)\n${_lines.map((l) => '- ${l.text}').join('\n')}';
}
