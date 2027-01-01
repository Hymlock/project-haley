// Haley's one way of finding a name the owner said among the real names on the phone
// (shortcuts, apps, contacts, files): by spelling and by sound, the way speech hears them.
// One clear winner is used; two or three close ones are offered ("Did you mean X or Y?");
// nothing close is said so. A name the owner confirms is remembered for what was heard,
// so the same words work the first time next time (owner, Dec 8: "HYMLOCK Groves").

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:shared_preferences/shared_preferences.dart';
import 'haley_ask.dart';
import 'haley_record.dart';
import 'haley_experience.dart';
import 'haley_undo.dart';
import 'haley_questions.dart';

/// What [HaleyNameMatch.resolve] found.
class NameResolution {
  const NameResolution._(this.sure, this.options);

  /// The one name meant, or null.
  final String? sure;

  /// Close names to offer when none is sure (best first, at most three); empty when nothing is close.
  final List<String> options;

  bool get none => sure == null && options.isEmpty;
}

enum NameForgetResult { forgotten, missing, failed }

class HaleyNameMatch {
  HaleyNameMatch({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  static final HaleyNameMatch instance = HaleyNameMatch();

  final DateTime Function() _clock;

  static const sureScore = 0.9;
  static const closeScore = 0.62;

  /// Lower case, letters and digits only, single spaces.
  static String plain(String s) => _fold(s.toLowerCase())
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ')
      .replaceAll(RegExp(r' +'), ' ')
      .trim();

  // Dot, Dec 8: accented letters were dropped ("José" matched as "jos"); they fold to their
  // plain letter instead. Names are only compared this way, never shown or stored folded.
  static const _accents = {
    'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'æ': 'ae',
    'ç': 'c', 'č': 'c', 'ć': 'c', 'ď': 'd', 'ð': 'd',
    'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ę': 'e', 'ě': 'e',
    'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ı': 'i',
    'ł': 'l', 'ñ': 'n', 'ń': 'n', 'ň': 'n',
    'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'œ': 'oe',
    'ř': 'r', 'š': 's', 'ś': 's', 'ş': 's', 'ß': 'ss', 'ť': 't', 'þ': 'th',
    'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u',
    'ý': 'y', 'ÿ': 'y', 'ž': 'z', 'ź': 'z', 'ż': 'z',
  };

  static String _fold(String s) {
    final b = StringBuffer();
    for (final ch in s.split('')) {
      b.write(_accents[ch] ?? ch);
    }
    return b.toString();
  }

  /// A rough sound key: how a word sounds, not how it is spelled ("him lock" and "hymlock" agree).
  static String soundKey(String s) {
    var t = plain(s).replaceAll(' ', '');
    if (t.isEmpty) return '';
    t = t
        .replaceAll('ph', 'f')
        .replaceAll('ck', 'k')
        .replaceAll('gh', 'g')
        .replaceAll('kn', 'n')
        .replaceAll('wr', 'r')
        .replaceAll(RegExp(r'c(?=[eiy])'), 's')
        .replaceAll('c', 'k')
        .replaceAll('q', 'k')
        .replaceAll('x', 'ks')
        .replaceAll('z', 's')
        .replaceAll('v', 'f')
        .replaceAll('d', 't')
        .replaceAll('b', 'p')
        .replaceAll(RegExp(r'(?<=[^aeiou])h'), '');
    final first = t[0];
    final rest = t.substring(1).replaceAll(RegExp(r'[aeiouyw]'), '');
    final out = StringBuffer(RegExp(r'[aeiouy]').hasMatch(first) ? 'a' : first);
    for (final ch in rest.split('')) {
      if (out.toString().endsWith(ch)) continue;
      out.write(ch);
    }
    return out.toString();
  }

  static int edits(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        cur[j] = math.min(math.min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      }
      prev = cur;
    }
    return prev[b.length];
  }

  static double _near(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    return 1 - edits(a, b) / math.max(a.length, b.length);
  }

  /// How well [heard] fits [name], 0 to 1.
  static double score(String heard, String name) {
    final h = plain(heard), n = plain(name);
    if (h.isEmpty || n.isEmpty) return 0;
    if (h == n) return 1;
    final hj = h.replaceAll(' ', ''), nj = n.replaceAll(' ', '');
    if (hj == nj) return 0.98;
    var best = _near(hj, nj);
    final hk = soundKey(h), nk = soundKey(n);
    // Sound alone proposes, never decides: it stays under the sure score.
    if (hk.length >= 3 && nk.length >= 3) best = math.max(best, _near(hk, nk) * 0.88);
    // Every word heard is in the name ("groves" for "HYMLOCK Groves"): close, never sure alone.
    final hw = h.split(' '), nw = n.split(' ');
    if (hw.every(nw.contains)) best = math.max(best, 0.8 + 0.1 * hw.length / nw.length);
    return best;
  }

  /// The names that fit [heard], best first, each with its score (only those at least close).
  static List<(String, double)> rank(String heard, Iterable<String> names) {
    final seen = <String>{};
    final out = <(String, double)>[];
    for (final n in names) {
      if (!seen.add(n)) continue;
      final s = score(heard, n);
      if (s >= closeScore) out.add((n, s));
    }
    out.sort((a, b) => b.$2.compareTo(a.$2));
    return out;
  }

  static String _aliasKey(String kind) => 'haley_name_alias_$kind';

  static Map<String, String> _aliasesIn(String? raw) {
    return raw == null ? {} : Map<String, String>.from(jsonDecode(raw) as Map);
  }

  Future<Map<String, String>> _aliases(String kind) async {
    try {
      return _aliasesIn(await HaleyRecord.read(_aliasKey(kind)));
    } on Object {
      return {};
    }
  }

  /// The owner confirmed [name] for what was [heard]: next time it is the one, at once.
  Future<void> remember(String kind, String heard, String name) async {
    final h = plain(heard);
    if (h.isEmpty || h == plain(name)) return;
    try {
      if (HaleyExperience.locked || await HaleyExperience.instance.paused) return;
      await HaleyRecord.update(_aliasKey(kind), (now) {
        if (HaleyExperience.locked) return null;
        final all = _aliasesIn(now);
        all.remove(h);
        all[h] = name;
        // The most recent 200 are kept.
        return jsonEncode(Map.fromEntries(all.entries.toList().reversed.take(200).toList().reversed));
      });
    } on Object {
      // Remembering is a convenience: the request already ran.
    }
  }

  /// The name the owner taught for [heard], if any (no guessing by spelling).
  Future<String?> taught(String kind, String heard) async => (await _aliases(kind))[plain(heard)];

  /// Every confirmed pick, of every kind, for the one learned list (W4.1). Copies nothing:
  /// each entry still lives in its own kind's store and is forgotten through [forget].
  Future<List<({String kind, String heard, String name})>> taughtEntries() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final out = <({String kind, String heard, String name})>[];
    for (final key in prefs.getKeys().where((k) => k.startsWith('haley_name_alias_'))) {
      final kind = key.substring('haley_name_alias_'.length);
      for (final e in (await _aliases(kind)).entries) {
        out.add((kind: kind, heard: e.key, name: e.value));
      }
    }
    out.sort((a, b) => '${a.kind} ${a.heard}'.compareTo('${b.kind} ${b.heard}'));
    return out;
  }

  /// Drops one confirmed mapping, distinguishing absence from a storage failure.
  Future<NameForgetResult> forget(String kind, String heard) async {
    final key = plain(heard);
    final pending = _pending;
    if (pending != null && pending.kind == kind && plain(pending.heard) == key) {
      _pending = null;
    }
    try {
      var had = false;
      final stored = await HaleyRecord.update(_aliasKey(kind), (now) {
        final all = _aliasesIn(now);
        had = all.remove(key) != null;
        return had ? jsonEncode(all) : null;
      });
      if (!stored) return NameForgetResult.failed;
      return had ? NameForgetResult.forgotten : NameForgetResult.missing;
    } on Object {
      return NameForgetResult.failed;
    }
  }

  /// The one name in [names] that [heard] means, or the close ones to ask about.
  Future<NameResolution> resolve(String kind, String heard, List<String> names) async {
    final h = plain(heard);
    final exact = [for (final n in names) if (plain(n) == h) n];
    if (exact.length == 1) return NameResolution._(exact.single, const []);
    final taught = (await _aliases(kind))[h];
    if (taught != null && names.contains(taught)) return NameResolution._(taught, const []);
    final ranked = rank(heard, names);
    if (ranked.isEmpty) return const NameResolution._(null, []);
    final best = ranked.first;
    final runnerUp = ranked.length > 1 ? ranked[1].$2 : 0.0;
    if (best.$2 >= sureScore && best.$2 - runnerUp >= 0.06) return NameResolution._(best.$1, const []);
    final close = [for (final r in ranked) if (best.$2 - r.$2 <= 0.15) r.$1].take(3).toList();
    return NameResolution._(null, close);
  }

  /// "Did you mean X?", "Did you mean X or Y?", "Did you mean X, Y or Z?"
  static String question(List<String> options) {
    if (options.length == 1) return 'Did you mean ${options.single}?';
    final head = options.sublist(0, options.length - 1).join(', ');
    return 'Did you mean $head or ${options.last}?';
  }

  ({String kind, String heard, List<String> options, Future<String> Function(String) run, void Function()? cancelled, DateTime until, bool keep, bool strict, bool announce})? _waiting;
  ({String kind, String heard, List<String> options, Future<String> Function(String) run, void Function()? cancelled, DateTime until, bool keep, bool strict, bool announce})? get _pending => _waiting;
  set _pending(({String kind, String heard, List<String> options, Future<String> Function(String) run, void Function()? cancelled, DateTime until, bool keep, bool strict, bool announce})? p) {
    _waiting = p;
    _shown.value = p == null ? const [] : List.unmodifiable(p.options);
  }

  /// What can be picked right now, for the screen and the card to show as buttons. Every question
  /// asked through here is on it, so no path can ask without showing the choices.
  final _shown = ValueNotifier<List<String>>(const []);
  ValueListenable<List<String>> get shown => _shown;
  List<String> get choices => waiting ? _shown.value : const [];

  /// The choice last made or used, for "no, I meant ..." and "ask me again".
  ({String kind, String heard, List<String> options, Future<String> Function(String) run, DateTime at})? _last;

  /// The one "which one?" for everything (owner, Dec 12: "that should have been automatic for all
  /// choices"): the choice made before for these words is used; otherwise the choices are said and
  /// shown, and the pick is done and remembered. [sure] is used without asking, and can be put
  /// right the same way.
  Future<String> choose(String kind, String heard, List<String> options, Future<String> Function(String name) run,
      {String? sure, String? Function()? refusal}) async {
    if (refusal?.call() case final String reason) return reason;
    final names = unique(options).take(6).toList();
    final before = await taught(kind, heard) ?? sure;
    // A protected caller can lose access while preference storage is loading.
    // Do not publish its labels or execute its remembered choice in that case.
    if (refusal?.call() case final String reason) return reason;
    if (before != null && names.contains(before)) {
      _last = (kind: kind, heard: heard, options: names, run: run, at: _clock());
      _used = before;
      return _doing(() => run(before));
    }
    return ask(kind, heard, names, run, announce: true);
  }

  /// Words that say the pick did not happen, wherever they stand. Too many only ask once more.
  static final _notDone = RegExp(
      r"\b(?:could not|couldn't|can't|cannot|did not (?:come up|work|answer|go)|was not (?:done|sent|taken|found)|not (?:on this phone|there any more|here any more|installed)"
      r"|(?:is|are) (?:already )?gone|has no phone number|nothing (?:changed|was (?:changed|started|done|sent))|stopped waiting|i need (?:access|permission)|^allow) ?\b",
      caseSensitive: false);

  /// Two choices with the same name can still be told apart.
  static List<String> unique(List<String> names) {
    final seen = <String, int>{};
    return [for (final n in names) (seen[n] = (seen[n] ?? 0) + 1) == 1 ? n : '$n, number ${seen[n]}'];
  }

  static final _meant = RegExp(r'^(?:no )?(?:i meant|i mean|not that one i meant|use) (?:the )?(.+)$');
  static final _again = RegExp(r'^(?:ask me (?:again|next time|which one)(?: next time)?|forget (?:that|my) (?:choice|pick|answer)|do ?nt remember (?:that|it)|stop remembering that)$');

  /// "No, I meant the other one" and "ask me next time", right after a choice was used.
  Future<String?> _correct(String said) async {
    final last = _last;
    if (last == null || _clock().difference(last.at) > const Duration(minutes: 2)) return null;
    final t = plain(said);
    if (_again.hasMatch(t)) {
      _last = null;
      return await forget(last.kind, last.heard) == NameForgetResult.failed
          ? 'I could not clear that choice. Try again.'
          : 'Okay. Next time you say "${last.heard}", I will ask which one.';
    }
    final m = _meant.firstMatch(t);
    if (m == null) return null;
    final other = RegExp(r'^other(?: one)?$').hasMatch(m[1]!) && last.options.length == 2
        ? last.options.firstWhere((o) => o != _used, orElse: () => last.options.last)
        : null;
    final r = rank(m[1]!, last.options);
    final pick = other ?? (r.isNotEmpty && (r.length == 1 || r.first.$2 - r[1].$2 >= 0.06) ? r.first.$1 : null);
    if (pick == null) return null;
    if (pick == _used) return null; // that is the one already used
    _endCallFirst = _called;
    final (before, after, _) = (_marksBefore, _marksAfter, _called);
    // What the first pick did is taken back first, where it did something that stays.
    final undo = HaleyUndo.instance;
    final stands = after > before && !await undo.takeBack(_group);
    _used = pick;
    _last = (kind: last.kind, heard: last.heard, options: last.options, run: last.run, at: _clock());
    final String done;
    try {
      done = await _doing(() => last.run(pick));
      if (!_notDone.hasMatch(done)) await remember(last.kind, last.heard, pick);
    } finally {
      _endCallFirst = false;
    }
    return stands ? '$done I could not take the first one back, so it still stands.' : done;
  }

  int _marksBefore = 0, _marksAfter = 0;
  bool _called = false, _endCallFirst = false;
  String? _group;

  /// True while a pick that replaces a direct call runs: the wrong call ends first.
  bool get endCallFirst => _endCallFirst;

  /// Runs a pick as one thing that "undo" takes back, and keeps what a correction needs to know.
  Future<String> _doing(Future<String> Function() run) async {
    _marksBefore = HaleyUndo.instance.marks;
    final said = await HaleyUndo.asOne(() {
      _group = HaleyUndo.instance.currentGroup;
      return run();
    });
    _marksAfter = HaleyUndo.instance.marks;
    _called = _did?['directCall'] == true;
    return said;
  }
  String? _used;

  /// What the waiting question is about ('app', 'shortcut', ...); null when none waits.
  String? get waitingKind => waiting ? _pending!.kind : null;

  int _requests = 0;
  int? _answerBy;

  /// A new request began (HaleyAsk).
  int newRequest() => ++_requests;

  bool isLatestRequest(int? request) => request != null && request == _requests;

  /// The question now waiting, for its buttons: one of a question since replaced does nothing.
  /// Null when none is.
  int? get questionId => waiting ? _question : null;
  int _question = 0;

  /// A question is waiting for the owner's pick.
  bool get waiting => _pending != null && _clock().isBefore(_pending!.until) && _requests <= (_answerBy ?? _requests);

  /// Asks which of [options] was meant; the owner's pick runs [run] and is remembered.
  /// [keep] false: the caller keeps the pick itself (the learning layer), nothing is stored here.
  /// [nextOnly]: only the owner's very next request can answer it, whatever comes after.
  /// [strict]: only a clear yes or the exact words count, never a number, a place in the list or a near match.
  String ask(String kind, String heard, List<String> options, Future<String> Function(String name) run,
      {void Function()? onCancelled, bool keep = true, bool nextOnly = false, bool strict = false, bool announce = false}) {
    _answerBy = nextOnly ? _requests + 1 : null;
    _question++;
    _pending = (kind: kind, heard: heard, options: options, run: run, cancelled: onCancelled, until: _clock().add(const Duration(seconds: 90)), keep: keep, strict: strict, announce: announce);
    // Its own choices and words answer it; asked now, it ends any older question's wait.
    final id = _question;
    return HaleyQuestions.instance.ask('which', question(options),
        waiting: () => waiting && _question == id, drop: clear, free: true);
  }

  /// The card closed or the phone locked: a waiting question is gone.
  void clear() => _pending = null;

  static const _ordinals = {'first': 0, 'one': 0, '1': 0, 'second': 1, 'two': 1, '2': 1, 'third': 2, 'three': 2, '3': 2,
    'fourth': 3, 'four': 3, '4': 3, 'fifth': 4, 'five': 4, '5': 4, 'sixth': 5, 'six': 5, '6': 5, 'last': -1};

  /// The owner added "remember it" (or "always") to their last answer: an explicit Remember,
  /// as opposed to a one-time pick (learning plan v3, round 4).
  bool lastAnswerRemember = false;

  /// "the gallery, remember it", "always the gallery", "the gallery from now on".
  static ({String rest, bool remember}) splitRemember(String t) {
    final m = RegExp(r'^(?:always |remember )?(.*?)(?:,? (?:and )?(?:remember (?:it|that|this)(?: for next time)?|always|from now on|every time|next time too))?$')
        .firstMatch(t.trim());
    final rest = (m?[1] ?? t).trim();
    return (rest: rest.isEmpty ? t.trim() : rest, remember: rest != t.trim());
  }

  /// What the pick also asks of the caller (an app or page to open), beside its words: without it a
  /// pick made on the card said "opening" and opened nothing. Read once, by whoever says the words.
  Map<String, Object?>? _did;
  void did(Map<String, Object?>? result) => _did = result;
  Map<String, Object?>? takeDid() {
    final r = _did;
    _did = null;
    return r;
  }

  /// What carries on once the question now waiting is answered and its pick done: the rest of a
  /// plan that stopped to ask. Only for that one question; a newer question or a no drops it.
  ({int question, Future<String?> Function(String picked) go})? _carry;
  void carryOn(Future<String?> Function(String picked) go) {
    final id = questionId;
    if (id != null) _carry = (question: id, go: go);
  }

  /// The waiting question was answered another way (an app named that she did not offer, opened
  /// as [done]): the rest of the request still carries on.
  Future<String> carryOnWith(String done) async {
    final carry = _carry?.question == questionId ? _carry : null;
    _carry = null;
    if (carry == null || _notDone.hasMatch(done)) return done;
    final more = await carry.go(done);
    return more == null || more.trim().isEmpty ? done : '$done $more';
  }

  /// The owner's answer to a waiting "Did you mean …?". Null when nothing waits or the words
  /// are a new request (the question is then dropped and the request goes on as usual).
  Future<String?> reply(String said) async {
    _did = null;
    final p = _pending;
    if (p == null) return _correct(said);
    if (!waiting) {
      _pending = null;
      return null;
    }
    // Taken before this was asked and only now its turn: not an answer to it.
    if (_answerBy != null && (HaleyAsk.current?.turn ?? _answerBy!) < _answerBy!) return null;
    final split = splitRemember(plain(said).replaceFirst(RegExp(r'^(?:um |uh |oh )'), ''));
    final t = split.rest;
    lastAnswerRemember = split.remember;
    // A choice said word for word (or its button tapped) is that one, whatever else is close.
    String? chosen = p.options.where((o) => plain(o) == plain(said)).firstOrNull ?? p.options.where((o) => plain(o) == t).firstOrNull;
    if (chosen == null && RegExp(r'^(?:no|nope|neither|none|none of them|neither of them|cancel|never ?mind|forget it|no thanks)$').hasMatch(t)) {
      _pending = null;
      _carry = null;
      p.cancelled?.call();
      return 'Okay, I left it.';
    }
    if (chosen == null && p.options.length == 1 &&
        RegExp(r'^(?:yes|yeah|yep|yup|sure|correct|right|that one|thats it|thats the one|yes please|ok|okay)$').hasMatch(t)) {
      chosen = p.options.single;
    }
    final ord = RegExp(r'^(?:the )?(?:number )?(first|second|third|fourth|fifth|sixth|last|one|two|three|four|five|six|[1-6])(?: one)?$').firstMatch(t);
    if (chosen == null && !p.strict && ord != null) {
      final i = _ordinals[ord[1]]!;
      final at = i < 0 ? p.options.length - 1 : i;
      if (at < p.options.length) chosen = p.options[at];
    }
    // "1235", "ending 12 35": a phone number is picked by its digits, however they were spaced.
    final digits = t.replaceAll(RegExp(r'[^0-9]'), '');
    if (chosen == null && !p.strict && digits.length >= 2 && RegExp(r'^(?:the )?(?:one )?(?:ending )?(?:in |with )?[0-9 ]+$').hasMatch(t)) {
      final ends = [for (final o in p.options) if (o.replaceAll(RegExp(r'[^0-9]'), '').endsWith(digits)) o];
      if (ends.length == 1) chosen = ends.single;
    }
    if (chosen == null && !p.strict) {
      final said2 = t.replaceFirst(RegExp(r'^(?:yes |yeah |i meant |i mean |the )'), '');
      final r = rank(said2, p.options);
      if (r.isNotEmpty && (r.length == 1 || r.first.$2 - r[1].$2 >= 0.06)) chosen = r.first.$1;
    }
    final carry = _carry?.question == _question ? _carry : null;
    _carry = null;
    _pending = null;
    if (chosen == null) return null;
    if (p.keep) {
      _last = (kind: p.kind, heard: p.heard, options: p.options, run: p.run, at: _clock());
      _used = chosen;
    } else {
      _last = null;
    }
    final pick = chosen;
    late final String done;
    String? more;
    // The pick and the rest of the request that stopped for it are one thing to undo.
    await HaleyUndo.asOne(() async {
      done = await _doing(() => p.run(pick));
      more = carry == null || _notDone.hasMatch(done) ? null : await carry.go('$pick. $done');
    });
    final result = more == null || more!.trim().isEmpty ? done : '$done $more';
    if (!p.keep || _notDone.hasMatch(done)) return result;
    await remember(p.kind, p.heard, pick);
    if (p.announce && !waiting && await taught(p.kind, p.heard) == pick) {
      return '$result Next time I will use that for "${p.heard}".';
    }
    return result;
  }
}
