// Durable local owner memory: confirmed facts and preferences only.
//
// Adapted from the Haley Studio donor (HaleyMemory + HaleyMemoryRanker):
// lexical ranking is authoritative and works without an encoder; an
// optional semantic scorer only re-ranks live entries, keyed by id+version,
// so a forgotten or superseded entry can never come back from a stale
// vector or a late callback.
//
// Rules:
// - Only the owner's own words (voice or typing) can write. Tool output,
//   OCR, app text and model text are refused as sources.
// - Every write (remember, correct, forget) is read back and applied only on
//   a yes in a separate turn.
// - Uncertain preferences Haley infers are suggestions: kept in RAM, never
//   stored or answered from until the owner confirms one.
// - Memory is data. It cannot grant permissions, consent or run anything;
//   permission-like entries are refused.
// - Storage is a MemoryBackend: one versioned payload written only by
//   compare-and-set with verified read-back. On Android that is the native
//   Keystore-encrypted store (ChannelMemoryBackend). A damaged or
//   undecryptable store is left as it is (no copies) and refused until the
//   owner resets it.

import 'dart:convert';
import 'sealed_fact_text.dart';
import 'haley_ask.dart';
import 'dart:math';

import 'dart:async';

import 'haley_forgotten.dart';
import 'haley_experience.dart';
import 'package:haley_core/link_merge.dart' as sync;
import 'package:haley_core/memory_ops.dart';
import 'package:haley_core/memory_log.dart';
import 'haley_owner_check.dart';
import 'haley_name_match.dart';
import 'memory_backend.dart';
import 'haley_undo.dart';
import 'haley_questions.dart';
import 'haley_skill_book.dart';

export 'memory_backend.dart';

/// An in-process observation made before generation. It holds no owner text,
/// is bound to one store and trusted turn, and grants no write permission.
final class HistoryWriteFence {
  const HistoryWriteFence._(this._owner, this._turnId, this._version, this._stamp, this._sameEra);
  final OwnerMemory _owner;
  final String _turnId;
  final String? _stamp, _sameEra;
  final int _version;
}

/// Exact History rows reviewed against one sealed store incarnation. The
/// review itself holds IDs, dates and counts, not conversation content.
final class HistoryRangeReview {
  HistoryRangeReview._(this._owner, this._version, this._stamp, this.from,
    this.until, Set<String> ids, this.exchangeCount, this.summaryCount)
      : _ids = Set.unmodifiable(ids);
  final OwnerMemory _owner;
  final int _version;
  final String _stamp;
  final DateTime from, until;
  final Set<String> _ids;
  final int exchangeCount, summaryCount;
  bool _used = false;
}

/// A local review of exactly the sealed revision Haley is allowed to tidy.
final class TidyStoreReview {
  const TidyStoreReview._(this._owner, this.version, this._stamp);
  final OwnerMemory _owner;
  final int version;
  final String? _stamp;
}

enum MemoryKind { fact, preference }

enum MemoryCommand { none, read, write }

enum MemorySource { ownerVoice, ownerTyped, toolContent, ocr, appText, model }

final class MemoryEntry {
  const MemoryEntry(this.id, this.kind, this.subject, this.value, this.version, this.updatedMs, {this.source, this.evidence});
  // Local provenance stays in the sealed fact even after outbox drainage.
  final SourceSpan? evidence;
  final String id;
  final MemoryKind kind;

  /// Normalized key, e.g. "dentist", "coffee".
  final String subject;
  final String value;
  final int version;
  final int updatedMs;

  /// Where Haley learned it: 'said' (the owner told her), 'noticed' (picked out of a
  /// conversation and approved), 'tidy' (merged by a tidy-up), or null for older entries.
  final String? source;

  Map<String, Object> toJson() => {
        'id': id,
        'kind': kind.name,
        'subject': subject,
        'value': value,
        'version': version,
        'updated': updatedMs,
        'src': ?source,
        'span': ?evidence?.toJson(),
      };

  static MemoryEntry fromJson(Map<String, dynamic> j) => MemoryEntry(
      j['id'] as String,
      MemoryKind.values.byName(j['kind'] as String),
      j['subject'] as String,
      j['value'] as String,
      j['version'] as int,
      j['updated'] as int,
      source: j['src'] as String?,
      evidence: j['span'] is Map ? SourceSpan.fromJson(j['span'] as Map) : null);
}

sealed class MemoryAnswer {
  const MemoryAnswer(this.spoken);
  final String spoken;
}

final class MemoryFound extends MemoryAnswer {
  const MemoryFound(this.entry, super.spoken);
  final MemoryEntry entry;
}

final class MemoryAmbiguous extends MemoryAnswer {
  const MemoryAmbiguous(this.options) : super('I found several possible saved memories.');
  final List<MemoryEntry> options;
}

final class MemoryNone extends MemoryAnswer {
  const MemoryNone(super.spoken);
}

/// A late store read is not evidence that a fact is missing.
final class MemoryReadTimedOut extends MemoryAnswer {
  const MemoryReadTimedOut() : super('I could not check your saved memory in time. Ask again.');
}

/// Optional re-ranker (on-device encoder). Gets only live entries.
abstract interface class SemanticScorer {
  Future<Map<String, double>> score(String query, List<MemoryEntry> live);
}

final class MemorySuggestion {
  const MemorySuggestion(this.subject, this.value);
  final String subject;
  final String value;
}

final class _Pending {
  _Pending(this.op, this.subject, this.value, this.kind, this.baseVersion,
      this.challenge, this.issuedMs, this.source, this.operation,
      {this.retiredId, this.journalId, this.reviewedFact, this.eraseReview});
  final String? retiredId, journalId;
  final MemoryEntry? reviewedFact;
  final TidyStoreReview? eraseReview;
  final MemoryOp? operation;
  final MemorySource source;
  final String challenge;
  final int issuedMs;
  final String op; // remember | correct | forget | reset
  final String subject;
  final String value;
  final MemoryKind kind;
  final int? baseVersion;
}

class OwnerMemory {
  OwnerMemory._(this._backend, this._clock);

  /// Optional on-device meaning match for spoken reads ("what's my ...").
  /// Scores only the live encrypted entries at query time; nothing is
  /// indexed or stored, so a forget is honoured immediately.
  SemanticScorer? scorer;

  final MemoryBackend _backend;
  final int Function() _clock;
  final Map<String, MemoryEntry> _entries = {}; // by subject
  int _floor = 0; // highest version any entry has ever had (replaces per-subject tombstones)
  int _version = 0; // backend version the RAM state came from
  bool _broken = false;
  final _rand = Random.secure();
  _Pending? _pending;
  final List<MemorySuggestion> _suggestions = [];
  int _epoch = 0; // bumps whenever the live entries change
  // Memory layers next to the facts, in the same encrypted payload (HaleyMemory):
  // personality lines with undo copies and archive, conversation episodes, and the
  // facts that are no longer true ("past", with the dates they held). Never answered as
  // a current fact, never counted against maxEntries.
  Map<String, Object?> _layers = const {};

  static const maxSubject = 60;
  static const maxValue = SealedFactText.maxLength;
  static const maxEntries = 500;
  static const challengeMs = 60000;
  static const casRetries = 5;
  static final _permissionish = RegExp(
      r'\b(allow|grant|permission|consent|authori[sz]e|admin|root|unlock|always (send|call|delete|install))\b',
      caseSensitive: false);
  // "Remember that the gate code is 4412" is as plain a fact as "my gate code": the whole fact
  // is in the sentence, so it needs no chat model (Motorola, Dec 27). It is read back first.
  static final _remember = RegExp(r'^remember (?:that )?(?:my|the) (.+?) (?:is|are) (.+)$', caseSensitive: false);
  static final _prefer = RegExp(r'^remember (?:that )?i (?:prefer|like) (.+?)(?: for (.+))?$', caseSensitive: false);
  // "Change my 6:30 alarm to 7" is about the phone, not about something saved.
  static final _change = RegExp(
      r'^(?:change|correct) my (?!(?:(?! (?:to|is|are) ).)*\b(?:alarms?|timers?|reminders?|meetings?|appointments?|events?|volume|brightness|ringtone|wallpaper|screen timeout|timeout|settings?|font|text size|theme|notes?|lists?)\b)(.+?) (?:to|is|are) (.+)$',
      caseSensitive: false);
  static final _forget = RegExp(r'^forget (?:about )?my (.+)$', caseSensitive: false);
  // Phone readings and the schedule are not memories: they go to their own routes.
  static final _ask = RegExp(
      r'^(?:what|who|when)(?:.s| is| are) my (?!(?:alarm|alarms|timer|timers|reminders?|shopping list|grocery list|to[ -]?do list|to[ -]?dos|task list|tasks|meeting|appointment today|battery|charge|storage|signal|wi-?fi|ip|data|altitude|speed|location|current location|next |schedule|calendar|steps|step count|screen time)\b)(.+?)\??$',
      caseSensitive: false);
  // A standalone positive only: "yes but no", "yes, forget everything" are not a yes.

  static bool isConfirmation(String text) => HaleyReply.isYes(text, verbs: const {'save', 'remember', 'change', 'forget', 'reset'});

  /// The way out of a damaged store. Said with nothing wrong, it changes nothing.
  static final _reset = RegExp(r"^(?:please )?(?:reset (?:my |your |haley's )?memory(?: file)?|start (?:my |your )?memory (?:fresh|over|again))$", caseSensitive: false);

  static const _stop = {'the', 'and', 'was', 'with', 'about', 'haley', 'what', 'who', 'when', 'my', 'is', 'are', 'for', 'a', 'an'};

  /// Host/desktop convenience over [FileMemoryBackend] (plaintext, never on a device).
  static Future<OwnerMemory> open(String path, {int Function()? clock, void Function(String stage)? commitHook}) =>
      openBackend(FileMemoryBackend(path, commitHook: commitHook), clock: clock);

  /// Production: pass ChannelMemoryBackend (encrypted native store).
  static const _localHistoryRollover = 'localHistoryRollover';
  static const historyRolloverMessage = 'Some older full conversations were removed when this device reached its history limit.';

  /// A backup or copy can carry history, not this device's retention receipt.
  /// Leave legacy snapshots byte-for-byte alone unless the local key exists.
  static String? transferableSnapshot(String payload) {
    try {
      final snapshot = jsonDecode(payload);
      if (snapshot is! Map<String, dynamic>) return null;
      if (!snapshot.containsKey(_localHistoryRollover)) return payload;
      snapshot.remove(_localHistoryRollover);
      return jsonEncode(snapshot);
    } on FormatException {
      return null;
    }
  }

  /// A backup payload with every forget made since it was taken carried over from [current].
  /// Facts forgotten since are erased (history scrubbed, relearning blocked). Null if unreadable.
  static Future<String?> carryErasures(String restored, String? current) async {
    // This is the same live snapshot the caller will use for the restore CAS.
    final live = OwnerMemory._(FakeMemoryBackend(), () => DateTime.now().millisecondsSinceEpoch);
    if (current != null && !live._apply(BackendSnapshot(BackendStatus.ok, 1, current))) {
      return null; // current erase state is unknown
    }
    final denied = live._denied, dead = live._dead, wiped = live._wiped;
    try {
      final j = SealedFactText.decode(restored);
      if (live._clearLineage != null && j['clearLineage'] != live._clearLineage) return null;
      // A backup never supplies replay work or receipts for this device.
      j.remove('outbox');
      j.remove(_localHistoryRollover);
      // Imported turns are history, not instructions to resume old learning.
      final savedLayers = j['layers'];
      if (savedLayers is Map) savedLayers.remove('pendingLearning');
      restored = jsonEncode(j);
    } on Object {
      return null;
    }
    final scratch = FakeMemoryBackend()..payload = restored..version = 1;
    final m = await openBackend(scratch);
    if (m._broken) return null;
    m._scratch = true; // instance-local: concurrent real forgets still notify
    final gone = [for (final e in m.live) if (dead.contains(e.id) || denied.contains(sync.fact(e.subject, e.value))) e.subject];
    final allDenied = {...m._denied, ...denied};
    final allDead = {...m._dead, ...dead};
    final allWiped = {...m._wiped, ...wiped};
    final safeHistory = _carryExactRedactions(m.layers, live.layers, allDenied, allDead, allWiped);
    final layers = _filteredLayers(safeHistory, allDenied, allWiped);
    final r = await m.commitChanges(source: MemorySource.ownerTyped, expectedVersion: scratch.version,
        erase: gone, forgotten: denied, dead: dead, wiped: wiped, layers: layers,
        op: MemoryOp(kind: MemoryOpKind.restore, subjects: gone));
    if (r != null) return null;
    // Record what the accepted restore actually changes. Diffing against the
    // backup misses facts removed from live memory or added back by restore.
    return live._encode(m._entries, max(live._floor, m._floor), m._layers,
        forgotten: m._denied, dead: m._dead, wiped: m._wiped,
        op: MemoryOp(kind: MemoryOpKind.restore));
  }

  /// An older backup can contain the original of a deliberately redacted
  /// turn. Substitute only a uniquely identified, deletion-only version
  /// already present in the live sealed store. Never import a newer turn,
  /// revive a removed replacement, or derive safety from a matching date.
  static Map<String, Object?> _carryExactRedactions(
      Map<String, Object?> backup, Map<String, Object?> live,
      Set<String> denied, Set<String> dead, Set<String> wiped) {
    final oldRows = backup['episodes'], liveRows = live['episodes'];
    if (oldRows is! List || liveRows is! List || dead.isEmpty) return backup;

    Map<String, Map?> uniqueTurns(List rows) {
      final found = <String, Map?>{};
      for (final row in rows.whereType<Map>()) {
        final turn = row['turnId'];
        if (turn is String && _historyTurnId.hasMatch(turn)) {
          found[turn] = found.containsKey(turn) ? null : row;
        }
      }
      return found;
    }

    final oldByTurn = uniqueTurns(oldRows), liveByTurn = uniqueTurns(liveRows);
    var changed = false;
    Object? replace(Object? item) {
      if (item is! Map) return item;
      final turn = item['turnId'];
      if (turn is! String || !identical(oldByTurn[turn], item)) return item;
      final priorId = _journalId('episodes', item);
      final next = liveByTurn[turn], currentId = _journalId('episodes', liveByTurn[turn]);
      if (priorId == null || !dead.contains(priorId) || next == null ||
          currentId == null || dead.contains(currentId) || currentId == priorId ||
          item['at'] != next['at'] || item['source'] != next['source'] ||
          item['rootTurnId'] != next['rootTurnId'] ||
          !const {'ownerVoice', 'ownerTyped'}.contains(next['source']) ||
          !next.keys.every(const {'at', 'u', 'h', 'source', 'turnId', 'rootTurnId'}.contains) ||
          (item['h'] != next['h'] && next['h'] != '') ||
          _deniedRow(next, denied, wiped, true)) return item;
      final oldText = item['u'], newText = next['u'];
      if (oldText is! String || newText is! String || oldText.length != newText.length || oldText == newText) return item;
      for (var i = 0; i < oldText.length; i++) {
        if (oldText.codeUnitAt(i) != newText.codeUnitAt(i) && newText.codeUnitAt(i) != 0x20) return item;
      }
      changed = true;
      return next;
    }

    final episodes = [for (final item in oldRows) replace(item)];
    return changed ? {...backup, 'episodes': episodes} : backup;
  }

  static Future<OwnerMemory> openBackend(MemoryBackend backend, {int Function()? clock}) async {
    final m = OwnerMemory._(backend, clock ?? () => DateTime.now().millisecondsSinceEpoch);
    await m._reload();
    return m;
  }

  /// What the owner wrote most recently (their USER.md facts, by exact subject),
  /// supplied by HaleyMemory. The owner-authorized read path answers from these
  /// before learned values, on every surface (audit, finding 1).
  static Map<String, String> Function()? writtenFacts;

  // A question about the current controls is not a request for a personal fact.
  static RegExpMatch? _subjectMatch(String text) {
    final match = _ask.firstMatch(text);
    return match != null && !HaleySkillBook.screenQuestion(text) ? match : null;
  }

  static final _keepIt = RegExp(
      r"[,.;:!]*\s+(?:(?:and|so|please|now|just|can you|could you|haley)\s+)*(?:(?:commit(?:ted)?|save|put|store|keep|add|log|write)\s+(?:it|that|this)\s+(?:down\s+)?(?:to|in|into)\s+(?:your\s+|my\s+|the\s+)?(?:long[- ]term\s+)?memory|commit(?:ted)?\s+to\s+(?:your\s+)?memory|(?:remember|memori[sz]e|(?:do not|don.t) forget)\s+(?:it|that|this))(?:\s+(?:for me|please|haley))*$",
      caseSensitive: false);
  static final _keepThis = RegExp(
      r"^(?:please\s+|haley,?\s+)*(?:commit\s+(?:this\s+)?to\s+(?:your\s+)?memory|(?:save|put|store|add|keep)\s+(?:this\s+)?(?:to|in|into)\s+(?:your\s+)?memory|memori[sz]e|(?:do not|don.t) forget)(?:\s+that)?[\s:,]+(?=\S)",
      caseSensitive: false);
  static final _called = RegExp(
      r"^(?:(?:hi|hey|hello|so|well|actually|okay|ok|haley|remember|that),?\s+)*(?:my name\s*(?:is|.s)|i am called|i.m called|you can call me|they call me|the name is|the name.s)\s+((?!(?:not|on|in|the|a|an|already|also|spelled|what|and|for|there|it)\b)[\p{L}][\p{L}'\u2019.-]*(?:\s+(?!(?:and|but|because|so|is|what|can|please)\b)[\p{L}][\p{L}'\u2019.-]*){0,3})$",
      caseSensitive: false, unicode: true);
  static final _mine = RegExp(
      r"^(?:please\s+|haley,?\s+)*(?:(?:do|can) you (?:still )?(?:know|remember|recall|tell me)|tell me|say|call|recall|what do you (?:call me|have as)|i (?:just |already )?(?:gave|told|typed)(?: you)?)\s+(?:what\s+)?my (?:(?:first|full|own) )?name(?:\s+is)?(?:\s+(?:from|in) (?:your |my )?memory)?$|^who am i$|^what (?:do you call me|am i called)$",
      caseSensitive: false);

  static final _bareTail = RegExp(r"^\s+(?:remember|memori[sz]e|(?:do not|don.t) forget)", caseSensitive: false);
  static final _asksIt = RegExp(r"\b(?:do|does|did|can|can.t|cannot|could|couldn.t|will|would|won.t|don.t|didn.t|not|never|you|i|to)$", caseSensitive: false);

  /// Whether [tail] asks to keep what comes before it. "I can't remember that" and "..., do you
  /// remember that" ask nothing of the kind.
  static bool _tells(String before, String tail) => !_bareTail.hasMatch(tail) && !_asksIt.hasMatch(before.trim());

  /// The many ways of saying one thing, in the words the rest of this file reads. "My name is Ann.
  /// Commit it to memory" was talked about and never saved (owner's phone, Dec 14).
  static String plain(String said) {
    var t = _clean(said);
    var keep = false;
    final tail = _keepIt.firstMatch(t);
    if (tail != null && tail.start > 0 && _tells(t.substring(0, tail.start), tail[0]!)) {
      t = _clean(t.substring(0, tail.start).replaceFirst(RegExp(r'[,;:.!]+$'), ''));
      keep = true;
    }
    final lead = _keepThis.firstMatch(t);
    if (lead != null) {
      t = t.substring(lead.end);
      keep = true;
    }
    if (_mine.hasMatch(t)) return 'what is my name';
    if (_called.firstMatch(t) case final m?) return 'remember my name is ${m[1]}';
    if (!keep) return _clean(said);
    t = t.replaceFirst(RegExp(r'^remember (?:that )?', caseSensitive: false), '');
    return 'remember ${t.replaceFirstMapped(RegExp(r"^my (.+?)['\u2019]s (?=\S)", caseSensitive: false), (m) => RegExp(r'\b(?:is|are)\b', caseSensitive: false).hasMatch(t) ? m[0]! : 'my ${m[1]} is ')}';
  }

  /// The subject a read question asks about ("what is my locker" -> "locker"), or null
  /// when [text] is not a read question. Pure.
  static String? askedSubject(String text) {
    final m = _subjectMatch(plain(text));
    return m == null ? null : _norm(m.group(1)!);
  }

  // A spoken correction can explicitly ask us to remember a first name.
  // Canonicalize only that named slot, through the same read-back and yes.
  static final _firstNameCorrection = RegExp(
    r"^you were supposed to remember (?:that )?my first name is ([\p{L}][\p{L}'-]{0,39})$",
    caseSensitive: false, unicode: true,
  );

  static String _memoryWords(String text) {
    final words = plain(text);
    final correction = _firstNameCorrection.firstMatch(words);
    return correction == null ? words : 'remember my first name is ${correction[1]}';
  }

  /// Pure: what [handle] would treat [text] as, without touching any state.
  static void Function(String line)? readTrace;

  static MemoryCommand commandOf(String text) {
    final t = _memoryWords(text);
    if (_subjectMatch(t) != null) return MemoryCommand.read;
    if (_reset.hasMatch(t) || _forget.hasMatch(t) || _change.hasMatch(t) || _prefer.hasMatch(t) || _remember.hasMatch(t)) {
      return MemoryCommand.write;
    }
    return MemoryCommand.none;
  }

  bool get broken => _broken;

  // "What is the gate code?" for a fact saved as "the gate code is 4412". Never a memory read by
  // itself (that would take "what is the time"): only a lookup of a fact saved by exactly that name.
  static final _askThe = RegExp(r'^(?:what|who|when|where)(?:.s| is| are| was) the (.+?)\??$', caseSensitive: false);

  /// The exact name a "what is the …" question asks for, or null. Pure.
  static String? theSubject(String text) {
    final m = _askThe.firstMatch(_clean(text));
    return m == null || HaleySkillBook.screenQuestion(text) ? null : _norm(m.group(1)!);
  }

  /// True when a fact is saved under exactly [subject] (normalized) in the store as it is now.
  Future<bool> hasExact(String subject) async => await _reload() && _entries.containsKey(_norm(subject));

  /// The last question found nothing saved (and the store could be read).
  bool missed = false;
  bool get awaitingAnswer => _pending != null;

  /// The live challenge the caller must hand back with the owner's answer.
  String? get pendingChallenge => _pending?.challenge;

  /// Source of the turn that opened the pending read-back.
  MemorySource? get pendingSource => _pending?.source;

  bool get resetPending => _pending?.op == 'reset';
  // Removing the source exchange exceeds approval for a fact edit alone.
  bool get requiresFreshReview => resetPending || _pending?.op == 'forgetPast';

  static bool _owner(MemorySource s) => s == MemorySource.ownerVoice || s == MemorySource.ownerTyped;
  List<MemorySuggestion> get suggestions => List.unmodifiable(_suggestions);

  /// The owner chose to start fresh after a damaged or unreadable store.
  Future<String> resetAfterCorruption() async {
    _pending = null;
    final r = await _backend.reset();
    if (r.status != BackendStatus.empty) return 'I could not reset my memory.';
    _broken = false;
    _apply(r);
    _epoch++;
    return 'Memory reset.';
  }

  /// Haley infers a possible preference from conversation: never stored.
  void suggest(String subject, String value) {
    final s = _norm(subject);
    if (s.isEmpty || _permissionish.hasMatch('$s $value')) return;
    _suggestions.removeWhere((x) => x.subject == s);
    _suggestions.add(MemorySuggestion(s, _clean(value)));
  }

  /// Voice/typed command. Null when it is not a memory command.
  Future<String?> handle(String text, MemorySource source) async {
    final t = _memoryWords(text);
    final ask = _subjectMatch(t);
    missed = false;
    if (ask != null) {
      // Reads are owner-only too, and a foreign source must not learn saved values.
      if (!_owner(source)) return 'I only answer that for you directly.';
      // What the owner wrote in USER.md wins over a learned value, here in the shared
      // gate path as in the helper (audit, finding 1). Exact subject only.
      final provider = writtenFacts;
      if (provider != null) {
        final subject = askedSubject(text);
        final hit = subject == null ? null : provider()[subject];
        if (hit != null) return 'Your $subject is $hit.';
      }
      final r = await queryReadSubjectWithin(ask.group(1)!, semantic: scorer);
      // Which subject a read asked for and what kind of answer it got (no values), for the log.
      readTrace?.call('memory read '
          'keys=${_entries.keys.length} hasKey=${_entries.containsKey(_norm(ask.group(1)!))} got=${r.runtimeType}');
      missed = r is MemoryNone && !_broken;
      return resolveRead(r, ask.group(1)!);
    }
    if (_reset.hasMatch(t)) {
      if (!_owner(source)) return 'I only do that when you ask me yourself.';
      _pending = null;
      if (!await _damaged() && !await _reload() && !_broken) return _unavailable();
      if (!_broken) return 'My memory is working, so there is nothing to reset. To empty it, use Clear everything on the Memory page.';
      _pending = _newPending('reset', '', '', MemoryKind.fact, null, source);
      return 'My memory file is damaged and cannot be read. Start it fresh? I will keep the damaged file aside in case it can be recovered, and begin with an empty memory. Say yes to reset it.';
    }
    String op;
    String subject;
    var value = '';
    var kind = MemoryKind.fact;
    RegExpMatch? m;
    if ((m = _forget.firstMatch(t)) != null) {
      op = 'forget';
      subject = m!.group(1)!;
    } else if ((m = _change.firstMatch(t)) != null) {
      op = 'correct';
      subject = m!.group(1)!;
      value = m.group(2)!;
    } else if ((m = _prefer.firstMatch(t)) != null) {
      op = 'remember';
      kind = MemoryKind.preference;
      value = m!.group(1)!;
      subject = m.group(2) ?? m.group(1)!;
    } else if ((m = _remember.firstMatch(t)) != null) {
      op = 'remember';
      subject = m!.group(1)!;
      value = m.group(2)!;
    } else {
      return null;
    }
    if (!_owner(source)) {
      // Leaves any trusted pending read-back as it is.
      return 'I only remember things you tell me yourself, not text from apps, photos or tools.';
    }
    _pending = null;
    if (await _damaged()) return 'My memory file was damaged, so I am not using it. Say "reset my memory" to start it fresh.';
    final s = _norm(subject);
    value = _clean(value);
    if (value.length > SealedFactText.inlineLimit) {
      // Recover the exact original suffix when the parser only normalized
      // whitespace or terminal punctuation. Never include a command suffix.
      final escaped = value.split(' ').map(RegExp.escape).join(r'\s+');
      final original = RegExp(escaped + r'[.!?]*$', caseSensitive: false).firstMatch(text.trim());
      if (original != null) value = _value(original[0]!);
    }
    if (s.isEmpty || s.length > maxSubject || value.length > maxValue) return 'That is too long for me to remember.';
    if (_permissionish.hasMatch('$s $value')) {
      return 'I do not keep permissions in memory. Use the permission settings instead.';
    }
    if (!await _reload()) return _unavailable();
    final existing = _entries[s];
    switch (op) {
      case 'remember':
        if (existing != null) {
          if (existing.value.toLowerCase() == value.toLowerCase()) return 'I have that saved already: your ${existing.subject} is ${existing.value}.';
          return 'I already have your ${existing.subject} as ${existing.value}. Say change my ${existing.subject} to ... to correct it.';
        }
        if (_entries.length >= maxEntries) return 'My memory is full. Forget something first.';
        _pending = _newPending(op, s, value, kind, null, source, input: text);
        return kind == MemoryKind.preference
            ? 'Remember that you prefer $value${s == _norm(value) ? '' : ' for $s'}? Say yes to save it.'
            : 'Remember that your $s is $value? Say yes to save it.';
      case 'correct':
        if (existing == null) return 'I have nothing saved as your $s.';
        _pending = _newPending(op, s, value, existing.kind, existing.version, source, input: text);
        return 'Change your $s from ${existing.value} to $value? Say yes to change it.';
      default:
        if (existing == null) return _reviewRetired(s, source);
        final review = await reviewTidyStore();
        final current = _entries[s];
        if (review == null || current == null || !_sameReviewedFact(existing, current)) {
          return 'Memory changed while I was preparing that review. Nothing changed. Ask again.';
        }
        _pending = _newPending(op, s, '', current.kind, current.version, source,
            eraseReview: review);
        final also = mentions(current.value, subject: current.subject);
        return also == 0
            ? 'Forget your $s, ${existing.value}? Say yes to forget it.'
            : 'Forget your $s, ${existing.value}? I also found it in $also other '
                '${also == 1 ? 'place' : 'places'} (conversations, personality notes or old versions) and will '
                'remove it there too. Say yes to forget it.';
    }
  }

  /// Confirms a suggestion the owner accepts (still read back first).
  String? adoptSuggestion(String subject, MemorySource source) {
    if (!_owner(source)) return 'Only you can choose to keep a suggestion.';
    final s = _norm(subject);
    final i = _suggestions.indexWhere((x) => x.subject == s);
    if (i < 0) return null;
    final sg = _suggestions.removeAt(i);
    if (_entries.containsKey(s)) return 'I already have something saved for $s.';
    _pending = _newPending('remember', s, sg.value, MemoryKind.preference, null, source);
    return 'Remember that you prefer ${sg.value} for $s? Say yes to save it.';
  }

  /// The owner's answer in a fresh turn.
  Future<String> answer(String text,
      {required MemorySource source, required bool dedicatedTurn, required String? challenge}) async {
    final p = _pending;
    if (p == null) return 'I was not waiting for an answer.';
    // A foreign source can neither confirm nor cancel the owner's pending prompt.
    if (!_owner(source)) return 'Only you can answer that.';
    _pending = null;
    if (challenge == null || challenge != p.challenge) return 'That answer was for something else. Nothing changed.';
    if (_clock() - p.issuedMs > challengeMs) return 'That took too long, so nothing changed. Ask again.';
    if (!isConfirmation(text)) return 'Okay, I left it as it was.';
    if (!dedicatedTurn) return 'I need a separate yes for that. Nothing changed.';
    if (p.op == 'reset') {
      if (!await _damaged()) return 'My memory is working again, so I left it as it is.';
      if (await HaleyOwnerCheck.instance.stops("Reset Haley's memory") case final why?) return why;
      return resetAfterCorruption();
    }
    if (await _damaged()) return 'My memory file was damaged, so nothing changed.';
    if (p.op == 'forgetPast') return _forgetRetired(p, source);
    // Compare-and-set loop: re-read, re-check the read-back is still true, write at that version.
    const changed = 'That changed while I was asking, so nothing changed. Ask again.';
    final backend = _backend;
    for (var attempt = 0; attempt < casRetries; attempt++) {
      BackendSnapshot? verified;
      final review = p.eraseReview;
      if (review != null && backend is CheckedMemoryBackend) {
        final read = await backend.loadChecked();
        if (HaleyExperience.locked || !_checkedHistorySnapshot(read) ||
            read.version != review.version || read.stamp != review._stamp || !_apply(read)) return changed;
        verified = read;
      } else if (!await _reload()) {
        return _unavailable();
      }
      final now = _entries[p.subject];
      if ((p.baseVersion == null) != (now == null) || (now != null && now.version != p.baseVersion) ||
          (p.reviewedFact != null && (now == null || !_sameReviewedFact(p.reviewedFact!, now))) ||
          (review != null && (HaleyExperience.locked || _version != review.version))) {
        return changed;
      }
      if (p.op != 'forget' && _denied.contains(sync.fact(p.subject,p.value))) {
        return 'I have already forgotten that fact.';
      }
      if (p.op == 'remember' && _entries.length >= maxEntries) return 'My memory is full. Forget something first.';
      final next = Map<String, MemoryEntry>.of(_entries);
      var floor = _floor;
      final stamp = _clock();
      switch (p.op) {
        case 'remember':
          final v = floor + 1;
          next[p.subject] = MemoryEntry(_id(), p.kind, p.subject, p.value, v, stamp, source: 'said');
          floor = v;
        case 'correct':
          final v = now!.version + 1;
          next[p.subject] = MemoryEntry(now.id, now.kind, p.subject, p.value, v, stamp, source: 'said');
          floor = max(floor, v);
        default:
          next.remove(p.subject);
          floor = max(floor, now!.version + 1);
      }
      // A changed fact keeps the old one with its dates; a forgotten one is erased everywhere.
      final layers = now == null
          ? _layers
          : p.op == 'forget'
              ? _erased(_layers, now)
              : _withPast(_layers, now, stamp);
      final payload = _encode(next, floor, layers,
          op: p.operation, erased: [if (p.op == 'forget' && now != null) now]);
      if (review != null && HaleyExperience.locked) return changed;
      final r = verified == null ? await backend.commit(_version, payload)
          : await (backend as CheckedMemoryBackend).commitChecked(verified, payload);
      switch (r.status) {
        case BackendStatus.ok:
          _apply(r);
          onLocalChange?.call();
          _suggestions.removeWhere((x) => x.subject == p.subject);
          if (p.op == 'forget' && now != null) {
            _tellForgotten(now.value, now.subject);
            HaleyUndo.instance.cannot('I erased that everywhere, so I cannot bring it back.');
          } else {
            HaleyUndo.instance.did(() => _memoryBack(p.subject, p.value, now));
          }
          return switch (p.op) {
            'remember' => 'Saved.',
            'correct' => 'Changed. Your ${p.subject} is now ${p.value}.',
            _ => 'Forgotten.',
          };
        case BackendStatus.conflict:
          if (review != null) return changed;
          continue; // someone else wrote: re-read and re-check
        case BackendStatus.busy:
          return 'My memory is busy in another window, so nothing changed. Try again.';
        case BackendStatus.locked:
          return 'I can not use my memory while the phone is locked. Nothing changed.';
        case BackendStatus.tooLarge:
          return 'That would make my memory too large, so nothing changed.';
        default:
          await _reload(); // RAM follows whatever is authoritative now
          return 'I could not save that, so nothing changed.';
      }
    }
    return 'My memory kept changing while I tried, so nothing changed. Try again.';
  }

  // 20cac03 retained spans in pending operations, but not on past rows.
  // The exact retirement delta must include both the removed ID and this
  // complete historical row. Only the matching earlier admission can prove
  // which turn it came from. Drained, ambiguous or partial chains stay closed.
  ({String id, SourceSpan span})? _legacyRetirement(Map<String, Object?> row) {
    if (row['src'] != 'noticed' || row['from'] is! int || row['to'] is! int) return null;
    final subject = row['subject'];
    final snapshot = jsonEncode(row);
    String? id;
    int? retirement;
    for (final (index, op) in _outbox.pending.indexed) {
      final removed = op.delta.where((d) => d['t'] == 'fact-' && d['s'] == subject).toList();
      if (removed.isEmpty) continue;
      final written = op.delta.where((d) => d['k'] == 'past').expand<Object?>((d) {
        if (d['t'] == 'row') return [d['v']];
        if (d['t'] == 'layer' && d['v'] is List) return d['v'] as List;
        return const [];
      }).where((e) => jsonEncode(e) == snapshot).length;
      if (written == 0) continue;
      if (written != 1 || retirement != null || removed.length != 1 || removed.single['id'] is! String) return null;
      id = removed.single['id'] as String;
      retirement = index;
    }
    if (id == null || id.isEmpty || retirement == null) return null;
    SourceSpan? evidence;
    for (final op in _outbox.pending.take(retirement)) {
      for (final change in op.delta) {
        final entry = change['e'];
        if (change['t'] != 'fact' || entry is! Map || entry['id'] != id) continue;
        if (entry['subject'] != subject || entry['src'] != 'noticed' ||
            entry['updated'] != row['from'] || entry['value'] != row['value'] ||
            entry['kind'] != row['kind'] || evidence != null ||
            !const {MemoryOpKind.remember, MemoryOpKind.correct}.contains(op.kind) ||
            op.spans.length != 1 || op.spans.single.turnId != op.turnId) return null;
        evidence = op.spans.single;
      }
    }
    return evidence == null ? null : (id: id, span: evidence);
  }

  // A retired fact is no longer a live entry. Only an exact local span
  // and a unique journal identity permit deleting its source conversation.
  // Do not infer lineage from a name, value substring, or a date.
  ({String value, String id, String journal, SourceSpan span})? _retiredProof(String subject) {
    if (_entries.containsKey(subject)) return null;
    final rows = past.where((e) => e['subject'] == subject).toList();
    if (rows.length != 1) return null;
    final row = rows.single;
    final legacy = !row.containsKey('factId') && !row.containsKey('span') ? _legacyRetirement(row) : null;
    final value = row['value'], id = row['factId'] ?? legacy?.id, raw = row['span'] ?? legacy?.span.toJson();
    if (value is! String || value.isEmpty || id is! String || id.isEmpty || raw is! Map) return null;
    SourceSpan span;
    try {
      span = SourceSpan.fromJson(raw);
    } on Object {
      return null;
    }
    final episodes = (_layers['episodes'] as List? ?? const []).whereType<Map>();
    final hits = episodes.where((e) => e['turnId'] == span.turnId).toList();
    if (hits.length != 1) return null;
    final ep = hits.single;
    final text = ep['u'];
    if (text is! String || span.end > text.length ||
        text.substring(span.start, span.end) != value ||
        !const {'ownerVoice', 'ownerTyped'}.contains(ep['source'])) return null;
    final journal = _journalId('episodes', ep);
    if (journal == null || episodes.where((e) => _journalId('episodes', e) == journal).length != 1) return null;
    // A shared source requires a separate review. Never silently remove
    // the other fact's evidence or a canonical spelling collision.
    final mark = sync.fact(subject, value);
    if (_entries.values.any((e) => e.id == id || e.evidence?.turnId == span.turnId ||
        sync.fact(e.subject, e.value) == mark)) return null;
    for (final other in past.where((e) => e['subject'] != subject)) {
      final proof = other['span'];
      if (other['factId'] == id || (proof is Map && proof['turn'] == span.turnId) ||
          sync.fact('${other['subject']}', '${other['value']}') == mark) return null;
    }
    return (value: value, id: id, journal: journal, span: span);
  }

  String _reviewRetired(String subject, MemorySource source) {
    if (!past.any((e) => e['subject'] == subject)) return 'I have nothing saved as your $subject.';
    final proof = _retiredProof(subject);
    if (proof == null) {
      return 'I found older information about your $subject, but I can’t verify a single source. Nothing was erased.';
    }
    _pending = _Pending('forgetPast', subject, proof.value, MemoryKind.fact, _version,
        _id() + _id(), _clock(), source, MemoryOp(kind: MemoryOpKind.erase,
            subjects: [subject], turnId: proof.span.turnId, spans: [proof.span]),
        retiredId: proof.id, journalId: proof.journal);
    return 'Forget the old value of your $subject, ${proof.value}, and its entire source conversation exchange? '
        'This cannot be undone. Say yes to confirm.';
  }

  Future<String> _forgetRetired(_Pending p, MemorySource source) async {
    const changed = 'That history changed while I was asking. Nothing was erased. Ask again.';
    if (!await _reload() || _version != p.baseVersion || HaleyExperience.locked) return changed;
    final proof = _retiredProof(p.subject);
    if (proof == null || proof.value != p.value || proof.id != p.retiredId ||
        proof.journal != p.journalId || proof.span.turnId != p.operation?.turnId ||
        proof.span.start != p.operation?.spans.single.start || proof.span.end != p.operation?.spans.single.end) return changed;
    final err = await commitChanges(source: source, expectedVersion: p.baseVersion,
        forgotten: {sync.fact(p.subject, proof.value)}, dead: {proof.id, proof.journal}, op: p.operation);
    if (err != null) return err;
    _tellForgotten(proof.value, p.subject);
    HaleyUndo.instance.cannot('I cannot bring back a forgotten memory.');
    return 'Forgotten.';
  }

  /// "Undo" of one saved memory: [subject] as it was ([old], or nothing), if it still says [value].
  Future<Undone> _memoryBack(String subject, String value, MemoryEntry? old) async {
    if (!await _reload()) return Undone.failed(_unavailable());
    final s = _norm(subject), now = _entries[s];
    if (now == null || now.value != value) return const Undone.gone('That memory has changed since, so I left it.');
    final err = old == null
        ? await commitChanges(erase: [s], expectedVersion: _version, source: MemorySource.ownerVoice)
        : await commitChanges(upserts: [(subject: s, value: old.value, kind: old.kind, source: old.source ?? 'said')], expectedVersion: _version, source: MemorySource.ownerVoice);
    if (err != null) return Undone.failed(err);
    return old == null ? const Undone.done('I took that out of my memory.') : Undone.done('Your $s is ${old.value} again.');
  }

  /// Cancel, stop, screen lock, focus loss, barge-in: the read-back dies.
  void cancel() => _pending = null;
  void invalidate() => _pending = null;

  static bool _sameReviewedFact(MemoryEntry a, MemoryEntry b) =>
      a.subject == b.subject && a.id == b.id && a.version == b.version &&
      a.value == b.value && a.kind == b.kind && a.updatedMs == b.updatedMs;

  _Pending _newPending(String op, String s, String value, MemoryKind kind, int? base, MemorySource source,
      {String? input, TidyStoreReview? eraseReview}) {
    // Keep proof from the proposal turn. The confirmation is a different turn.
    final operation = input == null ? null : evidence(
        op == 'correct' ? MemoryOpKind.correct : MemoryOpKind.remember, input, value);
    return _Pending(op, s, value, kind, base, _id() + _id(), _clock(), source, operation,
        reviewedFact: base == null ? null : _entries[s], eraseReview: eraseReview);
  }

  static MemoryOp evidence(MemoryOpKind kind, String input, String value, {String? turnId}) {
    final ask = HaleyAsk.current;
    final id = turnId ?? ask?.turnId ?? newOpId();
    final text = ask?.words ?? input;
    final start = text.lastIndexOf(value);
    return MemoryOp(kind: kind, turnId: id, rootTurnId: ask?.rootTurnId ?? id,
        spans: [if (start >= 0 && value.isNotEmpty) SourceSpan(id, start, start + value.length)]);
  }

  bool _deviceLocked = false;

  String _unavailable() => _broken
      ? 'My memory file was damaged, so nothing changed.'
      : _deviceLocked
          ? 'I can not use my memory while the phone is locked. Nothing changed.'
          : 'I could not read my memory just now, so nothing changed. Try again.';

  static String _nameReadKey(String subject) => _norm(subject)
      .replaceFirst(RegExp(r"['’]s(?=\s+name$)"), '');

  static bool isNamedReadSubject(String subject) {
    final key = _nameReadKey(subject);
    return key == 'name' || key.endsWith(' name');
  }

  /// A named slot is a direct lookup, not a request for a similar memory.
  /// "Dog name" and "dog's name" are equivalent, but "cat name" is not.
  static const ownerReadBudget = Duration(milliseconds: 350);

  /// Exact and personal reads must either return a current answer or stop
  /// here; they must never hand a timeout off as an unknown to a chat model.
  Future<MemoryAnswer> queryReadSubjectWithin(String subject, {
    SemanticScorer? semantic, Duration budget = ownerReadBudget,
  }) async {
    if (budget <= Duration.zero) return const MemoryReadTimedOut();
    final clock = Stopwatch()..start();
    bool expired() => clock.elapsed >= budget;
    try {
      final reply = await queryReadSubject(subject, semantic: semantic, expired: expired).timeout(budget);
      return expired() ? const MemoryReadTimedOut() : reply;
    } on TimeoutException {
      return const MemoryReadTimedOut();
    }
  }

  Future<MemoryAnswer> queryReadSubject(String subject, {SemanticScorer? semantic, bool Function()? expired}) async {
    final key = _nameReadKey(subject);
    if (!isNamedReadSubject(key)) {
      return semantic == null ? query(subject, expired: expired) : querySemantic(subject, semantic, expired: expired);
    }
    if (await _damaged() || !await _reload()) {
      return MemoryNone(_broken ? 'My memory file was damaged, so I am not using it.' : _unavailable());
    }
    if (expired?.call() ?? false) return const MemoryReadTimedOut();
    final matches = _entries.values.where((e) => _nameReadKey(e.subject) == key).toList();
    if (matches.isEmpty) return const MemoryNone('I do not have that saved.');
    if (matches.map((e) => e.value).toSet().length > 1) {
      final options = matches.take(3).toList();
      return MemoryAmbiguous(options);
    }
    final hit = matches.first;
    return MemoryFound(hit, _say(hit));
  }

  /// Narrow local query: exact subject first, then lexical ranking.
  Future<MemoryAnswer> query(String text, {bool Function()? expired}) async {
    if (await _damaged()) return const MemoryNone('My memory file was damaged, so I am not using it.');
    // Always answer from the store as it is now, so another session's forget is honoured.
    if (!await _reload()) {
      return MemoryNone(_broken ? 'My memory file was damaged, so I am not using it.' : _unavailable());
    }
    if (expired?.call() ?? false) return const MemoryReadTimedOut();
    final s = _norm(text);
    final exact = _entries[s];
    if (exact != null) return MemoryFound(exact, _say(exact));
    final ranked = _lexical(text);
    if (ranked.isEmpty) return const MemoryNone('I do not have that saved.');
    if (ranked.length > 1 && ranked[0].$2 - ranked[1].$2 < 0.15) {
      final opts = ranked.where((r) => ranked[0].$2 - r.$2 < 0.15).map((r) => r.$1).take(3).toList();
      return MemoryAmbiguous(opts);
    }
    return MemoryFound(ranked[0].$1, _say(ranked[0].$1));
  }

  /// Hybrid query with an optional scorer. Results that are not live at the
  /// end (forgotten, superseded or changed meanwhile) are dropped.
  Future<MemoryAnswer> querySemantic(String text, SemanticScorer scorer, {bool Function()? expired}) async {
    final lexical = await query(text, expired: expired);
    if (HaleyExperience.locked) return const MemoryNone('Unlock to check memory.');
    if (lexical is MemoryFound || lexical is MemoryReadTimedOut || _broken) return lexical;
    final epoch = _epoch, version = _version;
    final era = _shadowEra;
    final live = _entries.values.toList();
    final versions = {for (final e in live) e.id: e.version};
    Map<String, double> scores = const {};
    try {
      scores = await scorer.score(text, live);
    } catch (_) {
      // A failed scorer's lexical fallback still needs the fresh-storage check.
    }
    if (expired?.call() ?? false) return const MemoryReadTimedOut();
    if (HaleyExperience.locked || !await refresh() || HaleyExperience.locked) {
      return const MemoryNone('I could not check your saved memory.');
    }
    if (expired?.call() ?? false) return const MemoryReadTimedOut();
    if (epoch != _epoch || version != _version || era != _shadowEra) {
      return query(text, expired: expired); // memory changed during scoring; only fresh lexical matches
    }
    final best = scores.entries.where((e) => e.value >= 0.30 && versions.containsKey(e.key)).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (best.isEmpty) return lexical;
    final hit = live.firstWhere((e) => e.id == best.first.key);
    final current = _entries[hit.subject];
    if (current == null || current.id != hit.id || current.version != versions[hit.id] ||
        current.value != hit.value) return query(text, expired: expired);
    if (best.length > 1 && best[0].value - best[1].value < 0.085) {
      final opts = best.take(3).map((e) => live.firstWhere((x) => x.id == e.key)).toList();
      return MemoryAmbiguous(opts);
    }
    return MemoryFound(current, _say(current));
  }

  /// Every ambiguous read uses the same choice card. Pick only the exact
  /// fact that was offered: a correction or Forget invalidates a stale pick.
  Future<String> resolveRead(MemoryAnswer result, String heard) async {
    if (HaleyExperience.locked) return 'Unlock to check memory.';
    if (result is! MemoryAmbiguous) return result.spoken;
    final labels = HaleyNameMatch.unique([for (final e in result.options) 'your ${e.subject}']);
    return HaleyNameMatch.instance.choose('memory', heard, labels, (pick) async {
      const unavailable = 'I could not use that memory because it changed. Ask me again.';
      final i = labels.indexOf(pick);
      if (i < 0 || HaleyExperience.locked || !await refresh() || HaleyExperience.locked) return unavailable;
      final offered = result.options[i];
      final current = _entries[offered.subject];
      return current != null && current.id == offered.id && current.version == offered.version &&
          current.value == offered.value ? _say(current) : unavailable;
    }, refusal: () => HaleyExperience.locked ? 'Unlock to check memory.' : null);
  }

  String _say(MemoryEntry e) =>
      e.kind == MemoryKind.preference ? 'You prefer ${e.value}.' : 'Your ${e.subject} is ${e.value}.';

  List<(MemoryEntry, double)> _lexical(String q) {
    final want = _tokens(q);
    if (want.isEmpty) return const [];
    final out = <(MemoryEntry, double)>[];
    for (final e in _entries.values) {
      final have = _tokens('${e.subject} ${e.value}');
      final matched = want.where(have.contains).length;
      final score = matched / want.length;
      // One word must match fully; longer questions need two thirds, so "work phone" never returns the home phone.
      if (score >= (want.length == 1 ? 1.0 : 0.67)) out.add((e, score));
    }
    out.sort((a, b) => b.$2.compareTo(a.$2));
    return out;
  }

  static Set<String> _tokens(String s) => s
      .toLowerCase()
      .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
      .where((t) => t.length > 1 && !_stop.contains(t))
      .toSet();

  static String _clean(String s) => _value(s).replaceFirst(RegExp(r'[.!?]+$'), '');

  static String _value(String s) => s.length > SealedFactText.inlineLimit
      ? s.replaceAll(RegExp(r'[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f\u202a-\u202e\u2066-\u2069]'), ' ').trim()
      : s
      .replaceAll(RegExp(r'[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String _norm(String s) =>
      _clean(s).toLowerCase().replaceFirst(RegExp(r"^(my|the|your)\s+"), '').trim();

  String _id() => List.generate(8, (_) => _rand.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  // Tombstones share the encrypted CAS transaction with the memory they erase.
  // They live outside the editable memory layers, including undo and tidy.
  Set<String> _denied = {};
  Set<String> _dead = {};
  Set<String> _wiped = {};
  String? _shadowEra;
  bool _historyRolled = false;
  String? get historyRolloverNotice =>
      !_broken && !_deviceLocked && !HaleyExperience.locked && _historyRolled ? historyRolloverMessage : null;
  // Only a backup from the same post-clear lineage may replace this store.
  // Rotate independently of the shadow era (ordinary Forget still permits a
  // selective restore). This marker contains no user data.
  String? _clearLineage;
  /// An empty, old, or unreadable store never authorizes a shadow result.
  String? get shadowEra => _shadowEra;
  /// Memory v2 S1: ops awaiting the log and receipts of applied ops (same snapshot).
  MemoryOutbox _outbox = MemoryOutbox();
  MemoryOutbox get outbox => _outbox;
  Set<String> get forgottenFacts => Set.unmodifiable(_denied);
  Set<String> get forgottenIds => Set.unmodifiable(_dead);
  /// One-way marks of erased values, for keeping them out of synced journal rows.
  Set<String> get erasedMarks => Set.unmodifiable(_wiped);

  /// What a commit changes, against the state it was computed from (same CAS).
  List<Map<String, Object?>> _delta(Map<String, MemoryEntry> entries, Map<String, Object?> layers,
      Iterable<MemoryEntry> erased, {bool replaceLayers = false}) {
    final out = <Map<String, Object?>>[
      // One-way marks only: the log writer scrubs earlier rows with them.
      for (final e in erased) {'t': 'erase', 's': e.subject, 'id': e.id, 'm': sync.erasureMarks(e.subject, e.value).toList()},
    ];
    for (final s in {..._entries.keys, ...entries.keys}) {
      final was = _entries[s], now = entries[s];
      if (now == null) {
        out.add({'t': 'fact-', 's': s, 'id': was!.id});
      } else if (was == null || jsonEncode(was.toJson()) != jsonEncode(now.toJson())) {
        out.add({'t': 'fact', 'e': now.toJson()});
      }
    }
    if (!identical(layers, _layers)) {
      for (final k in {..._layers.keys, ...layers.keys}) {
        final was = _layers[k], now = layers[k];
        if (identical(was, now)) continue;
        if (!replaceLayers && was is List && now is List) {
          // Rows compared as a multiset: equal legacy rows keep their count.
          final count = <String, int>{};
          for (final x in was) {
            count.update(jsonEncode(x), (n) => n + 1, ifAbsent: () => 1);
          }
          for (final x in now) {
            count.update(jsonEncode(x), (n) => n - 1, ifAbsent: () => -1);
          }
          for (final e in count.entries) {
            // A removed row is named by its digest only: removal never copies text.
            for (var i = 0; i < e.value; i++) {
              out.add({'t': 'row-', 'k': k, 'h': sync.digest(e.key)});
            }
            for (var i = 0; i < -e.value; i++) {
              out.add({'t': 'row', 'k': k, 'v': jsonDecode(e.key)});
            }
          }
        } else if (jsonEncode(was) != jsonEncode(now)) {
          out.add({'t': 'layer', 'k': k, 'v': now});
        }
      }
    }
    return out;
  }

  // A peer may erase a fact after this device retired it. There is then
  // no live entry to drive _erased. Check structured values by subject and
  // value, and filter saved undo children individually, never as one blob.
  static bool _deniedRow(Object? row, Set<String> denies, Set<String> marks, bool mayHaveLegacyLong) {
    if (row is Map && row['subject'] is String && row['value'] is String) {
      return denies.contains(sync.fact(row['subject'], row['value']));
    }
    return marks.isNotEmpty && sync.mentionsErased(marks, row is Map ? row.values.join(' ') : '$row', mayHaveLegacyLong: mayHaveLegacyLong);
  }

  static List<Object?> _filteredRows(List rows, Set<String> denies, Set<String> marks, {bool mayHaveLegacyLong = true}) => [
    for (final row in rows)
      if (row is Map && (row['entries'] is List || row['episodes'] is List))
        {for (final e in row.entries)
          '${e.key}': e.value is List ? _filteredRows(e.value, denies, marks, mayHaveLegacyLong: mayHaveLegacyLong) : e.value}
      else if (!_deniedRow(row, denies, marks, mayHaveLegacyLong))
        row,
  ];

  static String? _journalId(String kind, Object? row) {
    if (row is! Map || !sync.journalKinds.contains(kind)) return null;
    try {
      return sync.journalRow(kind, row)['id'] as String;
    } on FormatException {
      return null;
    }
  }

  static Object? _withoutDeadJournal(String layer, Object? value, Set<String> dead) {
    if (dead.isEmpty || value is! List) return value;
    return [
      for (final row in value)
        if (!dead.contains(_journalId(layer, row)))
          if (row is Map && row.keys.any(sync.journalKinds.contains))
            {for (final e in row.entries) e.key: _withoutDeadJournal('${e.key}', e.value, dead)}
          else
            row,
    ];
  }

  static Set<String> _journalTombs(Iterable<String> dead) => dead
      .where((id) => sync.journalKinds.any((kind) => id.startsWith('$kind:'))).toSet();

  static Map<String, Object?> _filteredLayers(Map<String, Object?> layers, Set<String> denies, Set<String> marks) {
    if (denies.isEmpty && marks.isEmpty) return layers;
    return {
      for (final e in layers.entries)
        e.key: e.value is List ? _filteredRows(e.value as List, denies, marks) : e.value,
    };
  }

  /// An erase reaches pending change records too: the erased fact's values and any
  /// pending row mentioning an erased value leave the outbox in the same commit.
  static MemoryOutbox _scrubbed(MemoryOutbox box, Iterable<MemoryEntry> erased, Set<String> marks, {Set<String> denies = const {}, Set<String> deadJournal = const {}, bool clear = false, bool mayHaveLegacyLong = true}) {
    if (clear) {
      // Keep receipts and fences, while excising payloads from undrained ops.
      for (var i = 0; i < box.pending.length; i++) {
        final op = box.pending[i];
        box.pending[i] = op.withDelta([
          for (final row in op.delta)
            if (const {'erase', 'dead', 'deny', 'wipe'}.contains(row['t'])) row,
        ]);
      }
      return box;
    }
    if (erased.isEmpty && marks.isEmpty && denies.isEmpty && deadJournal.isEmpty) return box;
    final ids = {for (final e in erased) e.id};
    final subjects = {for (final e in erased) e.subject};
    // A forgotten fact's past values go with it, as _erased does in the store.
    bool pastOf(Object? x) => x is Map && subjects.contains(x['subject']);
    Map<String, Object?>? clean(Map<String, Object?> d) {
      switch (d['t']) {
        case 'fact':
          final e = d['e'] as Map;
          return ids.contains(e['id']) || subjects.contains(e['subject']) ||
              denies.contains(sync.fact(e['subject'] as String, e['value'] as String)) ? null : d;
        case 'row':
          if (pastOf(d['v'])) return null;
          final exact = _withoutDeadJournal('${d['k']}', [d['v']], deadJournal) as List;
          final keptRow = _filteredRows(exact, denies, marks, mayHaveLegacyLong: mayHaveLegacyLong);
          return keptRow.isEmpty ? null : {...d, 'v': keptRow.single};
        case 'layer':
          final v = _withoutDeadJournal('${d['k']}', d['v'], deadJournal);
          if (v is List) {
            return {...d, 'v': _filteredRows(v.where((x) => !pastOf(x)).toList(), denies, marks, mayHaveLegacyLong: mayHaveLegacyLong)};
          }
          return sync.mentionsErased(marks, jsonEncode(v), mayHaveLegacyLong: mayHaveLegacyLong) ? null : d;
        default:
          return d;
      }
    }
    for (var i = 0; i < box.pending.length; i++) {
      final op = box.pending[i];
      final next = [for (final d in op.delta) ?clean(d)];
      if (jsonEncode(next) != jsonEncode(op.delta)) box.pending[i] = op.withDelta(next);
    }
    return box;
  }

  /// The same scrub for one logged op; null when nothing in it changes.
  static MemoryOp? _scrubOp(MemoryOp op, Set<String> ids, Set<String> subjects, Set<String> marks, Set<String> denies, Set<String> deadJournal) {
    final box = MemoryOutbox()..pending.add(op);
    final fake = [for (final id in ids) MemoryEntry(id, MemoryKind.fact, subjects.isEmpty ? '' : subjects.first, '', 0, 0)];
    // _scrubbed matches by id and subject; give it every erased subject.
    final probe = [...fake, for (final s in subjects) MemoryEntry('', MemoryKind.fact, s, '', 0, 0)];
    final out = _scrubbed(box, probe, marks, denies: denies, deadJournal: deadJournal).pending.single;
    return jsonEncode(out.delta) == jsonEncode(op.delta) ? null : out;
  }

  bool deniedFact(String subject, String value) => _denied.contains(sync.fact(_norm(subject), value));

  // Metadata for deferred learning is local to this device. A fresh peer
  // snapshot may omit the native turn ID. Only reattach it to an identical
  // exchange, never to an unrelated turn with the same words or timestamp.
  Map<String, Object?> _reconcileQueue(Map<String, Object?> layers) {
    if (identical(layers, _layers)) return layers;
    final queue = layers['pendingLearning'];
    if (queue is! List || queue.isEmpty) return layers;
    final wanted = queue.whereType<String>().toSet();
    final episodes = layers['episodes'] as List? ?? const [];
    final found = {for (final e in episodes.whereType<Map>()) e['turnId']};
    final missing = wanted.difference(found.whereType<String>().toSet());
    if (missing.isEmpty) return layers;
    Object key(Map row) => (row['at'], row['u'], row['h'], row['source']);
    final local = <Object, Map>{};
    final ambiguous = <Object>{};
    for (final row in (_layers['episodes'] as List? ?? const []).whereType<Map>()) {
      if (!missing.contains(row['turnId'])) continue;
      if (local.containsKey(key(row))) ambiguous.add(key(row));
      local[key(row)] = row;
    }
    final repaired = [
      for (final row in episodes)
        if (row is Map && row['turnId'] == null && !ambiguous.contains(key(row)) && local.containsKey(key(row)))
          local.remove(key(row))!
        else
          row,
    ];
    final valid = {for (final row in repaired.whereType<Map>()) row['turnId']};
    return {...layers, 'episodes': repaired, 'pendingLearning': wanted.where(valid.contains).toList()};
  }

  String _encode(Map<String, MemoryEntry> entries, int floor, Map<String, Object?> layers, {
    Iterable<MemoryEntry> erased = const [],
    Iterable<String> forgotten = const [],
    Iterable<String> dead = const [],
    Iterable<String> wiped = const [],
    MemoryOp? op,
    Iterable<String> ack = const [],
    Map<String, String> drained = const {},
    bool invalidateShadow = false,
    bool historyRolled = false,
  }) {
    // A correction keeps the previous value in past. Forget must fence
    // every such value before the same commit discards those rows.
    if (erased.isNotEmpty && op?.kind != MemoryOpKind.clear) {
      final deniedValues = forgotten.toSet();
      final marks = wiped.toSet();
      for (final e in erased) {
        for (final value in _previousValues(e.subject)) {
          deniedValues.add(sync.fact(e.subject, value));
          marks.addAll(sync.erasureMarks(e.subject, value));
        }
      }
      forgotten = deniedValues;
      wiped = marks;
      // Keep exact tombstones for removed journal rows, including mentions
      // without a subject that a portable one-word mark cannot identify.
      final removed = dead.toSet();
      for (final key in sync.journalKinds) {
        final before = _layers[key];
        if (before is! List || identical(before, layers[key])) continue;
        final kept = {for (final row in (layers[key] as List? ?? const [])) _journalId(key, row)};
        for (final row in before) {
          final id = _journalId(key, row);
          if (id != null && !kept.contains(id)) removed.add(id);
        }
      }
      dead = removed;
    }
    layers = _reconcileQueue(layers);
    return SealedFactText.encode({
        // A local receipt, never a layer, delta, undo image or replica field.
        if ((_historyRolled || historyRolled) &&
            !const {MemoryOpKind.clear, MemoryOpKind.reset, MemoryOpKind.restore}.contains(op?.kind))
          _localHistoryRollover: true,
        if (op?.kind == MemoryOpKind.clear || _clearLineage != null)
          'clearLineage': op?.kind == MemoryOpKind.clear ? op!.id : _clearLineage,
        'shadowEra': (invalidateShadow || _shadowEra == null || erased.isNotEmpty ||
            op?.kind == MemoryOpKind.restore || op?.kind == MemoryOpKind.clear ||
            op?.kind == MemoryOpKind.reset || forgotten.any((m) => !_denied.contains(m)) ||
            wiped.any((m) => !_wiped.contains(m)) || dead.any((id) => !_dead.contains(id)))
            ? newOpId() : _shadowEra,
        'outbox': drained.isNotEmpty
            ? (MemoryOutbox.fromJson(_outbox.toJson())..drained(drained.keys, drained)).toJson()
            : (_scrubbed(MemoryOutbox.fromJson(_outbox.toJson()), erased, {...wiped,
                for (final e in erased) ...sync.erasureMarks(e.subject, e.value)}.difference(_wiped),
                denies: forgotten.toSet().difference(_denied),
                deadJournal: _journalTombs(dead).difference(_dead), clear: op?.kind == MemoryOpKind.clear,
                mayHaveLegacyLong: wiped.isNotEmpty)
              ..acknowledge(ack)
              ..add((op ?? MemoryOp(kind: MemoryOpKind.legacy, subjects: [for (final e in erased) e.subject]))
                  .withDelta([
                    ..._delta(entries, layers, erased, replaceLayers: op?.kind == MemoryOpKind.restore),
                    // Durable evidence: replay never confuses forget, retire and erase.
                    if (forgotten.toSet().difference(_denied).isNotEmpty) {'t': 'deny', 'h': forgotten.toSet().difference(_denied).toList()},
                    if (dead.toSet().difference(_dead).isNotEmpty) {'t': 'dead', 'ids': dead.toSet().difference(_dead).toList()},
                    if (wiped.toSet().difference(_wiped).isNotEmpty) {'t': 'wipe', 'm': wiped.toSet().difference(_wiped).toList()},
                  ])))
            .toJson(),
        if (_wiped.isNotEmpty || erased.isNotEmpty || wiped.isNotEmpty)
          'wiped': {..._wiped, ...wiped, for (final e in erased) ...sync.erasureMarks(e.subject, e.value)}.toList(),
        if (_denied.isNotEmpty || erased.isNotEmpty || forgotten.isNotEmpty)
          'denied': {..._denied, ...forgotten, for(final e in erased) sync.fact(e.subject,e.value)}.toList(),
        if (_dead.isNotEmpty || erased.isNotEmpty || dead.isNotEmpty)
          'dead': {..._dead, ...dead, for(final e in erased) e.id}.toList(),
        'schema': 2,
        'floor': floor,
        'entries': [for (final e in entries.values) e.toJson()],
        if (layers.isNotEmpty) 'layers': layers,
      });
  }

  /// The memory layers (see HaleyMemory and HaleyPersonalityGrowth).
  Map<String, Object?> get layers => _layers;

  /// Live facts and preferences, for retrieval and the memory page.
  static void Function()? onLocalChange;
  int get syncVersion => _version;
  /// Measure a single committed snapshot on demand, including its queue and undo data.
  Future<String> capacityReport() async {
    final snapshot = await _backend.load();
    if (snapshot.status == BackendStatus.empty) {
      return '0 of $maxEntries fact slots used. Sealed payload: 0 of ${MemoryBackend.maxPayloadBytes} bytes.';
    }
    if (snapshot.status != BackendStatus.ok || snapshot.payload == null) return 'Memory usage is unavailable.';
    try {
      final payload = snapshot.payload!;
      final decoded = SealedFactText.decode(payload);
      final facts = (decoded['entries'] as List).length;
      return '$facts of $maxEntries fact slots used. Sealed payload: ${utf8.encode(payload).length} of ${MemoryBackend.maxPayloadBytes} bytes.'
          '${decoded[_localHistoryRollover] == true && !HaleyExperience.locked ? ' $historyRolloverMessage' : ''}';
    } on Object {
      return 'Memory usage is unavailable.';
    }
  }

  List<MemoryEntry> get live => List.unmodifiable(_entries.values);

  /// Facts that stopped being true, newest last: {subject, value, kind, from, to, src}.
  List<Map<String, Object?>> get past => [
        for (final p in (_layers['past'] is List ? _layers['past'] as List : const []))
          if (p is Map) Map<String, Object?>.from(p),
      ];

  static const maxPast = 300;

  /// Graphiti-style invalidation: [old] stops being true now; kept with its dates.
  Map<String, Object?> _withPast(Map<String, Object?> layers, MemoryEntry old, int nowMs) {
    final list = [
      ...(layers['past'] is List ? layers['past'] as List : const []),
      {
        'subject': old.subject,
        'value': old.value,
        'kind': old.kind.name,
        'factId': old.id,
        'span': ?old.evidence?.toJson(),
        'from': old.updatedMs,
        'to': nowMs,
        if (old.source != null) 'src': old.source,
      },
    ];
    return {...layers, 'past': list.length > maxPast ? list.sublist(list.length - maxPast) : list};
  }

  // ---- Forget means forget (owner, Dec 6) -------------------------------------------------

  /// Told the value of every erased memory, so caches outside this store drop it too.
  static final List<void Function(String value)> forgottenListeners = [];
  /// A scratch store preparing a restore: it never notifies the real forget ledger.
  bool _scratch = false;
  static void _tellForgotten(String value, [String subject = '']) {
    // The forget itself is kept, as fingerprints only (HaleyForgotten).
    unawaited(HaleyForgotten.note(subject, value));
    for (final l in List.of(forgottenListeners)) {
      try {
        l(value);
      } catch (_) {}
    }
  }

  Iterable<String> _previousValues(String subject) sync* {
    for (final row in (_layers['past'] as List? ?? const []).whereType<Map>()) {
      if (row['subject'] == subject && row['value'] is String) yield row['value'] as String;
    }
  }

  // Do not erase "carpet" for "car", or match a fragment of an opaque ID.
  static final _word = RegExp(r'[\p{L}\p{M}\p{N}_]', unicode: true);
  static bool _hit(Object? v, Set<String> needles) {
    final text = '$v'.toLowerCase();
    for (final needle in needles) {
      for (final match in needle.allMatches(text)) {
        if (match.start > 0 && _word.hasMatch(needle[0]) && _word.hasMatch(text[match.start - 1])) continue;
        if (match.end < text.length && _word.hasMatch(needle[needle.length - 1]) && _word.hasMatch(text[match.end])) continue;
        return true;
      }
    }
    return false;
  }

  Set<String> _needles(String value, String? subject) => {
    for (final v in [value, if (subject != null) ..._previousValues(subject)])
      if (v.trim().length >= 3) v.trim().toLowerCase(),
  };

  int mentions(String value, {String? subject}) {
    final needle = _needles(value, subject);
    var n = 0;
    void walk(Object? v) {
      if (v is List) {
        for (final x in v) {
          if (x is Map && x.values.any((y) => y is List)) {
            walk(x.values.toList());
          } else if (x is List) {
            walk(x);
          } else if (_hit(x is Map ? x.values.join(' ') : x, needle)) {
            n++;
          }
        }
      } else if (v is Map) {
        walk(v.values.toList());
      }
    }

    walk(_layers);
    return n;
  }

  static const _rangeChanged = 'History changed after review. Review the dates again. Nothing was deleted.';
  static const tidyChanged = 'Memory changed after review. Ask me to tidy it again. Nothing changed.';

  /// Align the in-process contents to the exact durable store before review.
  Future<TidyStoreReview?> reviewTidyStore() async {
    if (HaleyExperience.locked) return null;
    final backend = _backend;
    if (backend is CheckedMemoryBackend) {
      final read = await backend.loadChecked();
      if (HaleyExperience.locked || !_checkedHistorySnapshot(read) || !_apply(read)) return null;
      return TidyStoreReview._(this, read.version, read.stamp);
    }
    if (!await _reload() || HaleyExperience.locked) return null;
    return TidyStoreReview._(this, _version, null);
  }

  /// Select a half-open range of complete local calendar days, including folded
  /// summaries with an anchor in those days. Facts and other dates are not targets.
  Future<HistoryRangeReview?> reviewHistoryRange(DateTime from, DateTime until) async {
    final backend = _backend;
    final lo = from.millisecondsSinceEpoch, hi = until.millisecondsSinceEpoch;
    if (hi <= lo || HaleyExperience.locked || backend is! CheckedMemoryBackend) return null;
    final read = await backend.loadChecked();
    if (HaleyExperience.locked || !_checkedHistorySnapshot(read)) return null;
    final state = OwnerMemory._(FakeMemoryBackend(), _clock);
    if (!state._apply(read)) return null;
    final ids = <String>{};
    bool select(Map layer) {
      for (final kind in sync.journalKinds) {
        final rows = layer[kind];
        if (rows == null) continue;
        if (rows is! List) return false;
        final counts = <String, int>{};
        final selected = <String>[];
        for (final row in rows) {
          final id = _journalId(kind, row);
          if (id == null || row is! Map || row['at'] is! int) return false;
          counts.update(id, (n) => n + 1, ifAbsent: () => 1);
          final at = row['at'] as int;
          if (at >= lo && at < hi) selected.add(id);
        }
        // A duplicate within one snapshot is ambiguous. The same immutable
        // record in separate undo copies is expected and counts only once.
        if (selected.any((id) => counts[id] != 1)) return false;
        ids.addAll(selected);
      }
      return true;
    }

    if (!select(state._layers)) return null;
    final undo = state._layers['tidyUndo'];
    if (undo != null) {
      if (undo is! List) return null;
      for (final image in undo) {
        if (image is! Map || !select(image)) return null;
      }
    }
    return HistoryRangeReview._(this, read.version, read.stamp!, from, until, ids,
        ids.where((id) => id.startsWith('episodes:')).length,
        ids.where((id) => id.startsWith('summaries:')).length);
  }

  Future<String?> eraseReviewedHistoryRange(HistoryRangeReview review) async {
    if (HaleyExperience.locked || !identical(review._owner, this) || review._used ||
        review._ids.isEmpty) return _rangeChanged;
    review._used = true;
    return commitChanges(source: MemorySource.ownerTyped, expectedVersion: review._version,
        historyRangeReview: review, dead: review._ids, op: MemoryOp(kind: MemoryOpKind.erase));
  }

  /// Delete one reviewed exchange by portable identity, not by loose text or date.
  /// Also fences exact stored summaries whose first exchange is that source.
  Future<String?> eraseReviewedEpisode(Map<String, Object?> reviewed) async {
    const changed = 'That conversation changed or is ambiguous. Nothing was deleted.';
    final id = _journalId('episodes', reviewed);
    if (id == null || !await refresh() || HaleyExperience.locked) return changed;
    final eps = _layers['episodes'] as List? ?? const [];
    final matches = eps.where((row) => _journalId('episodes', row) == id).toList();
    if (matches.length != 1) return changed;
    final selected = matches.single as Map;
    if (reviewed['turnId'] != selected['turnId']) return changed;
    final tombs = <String>{id};
    for (final summary in (_layers['summaries'] as List? ?? const []).whereType<Map>()) {
      if (summary['at'] == selected['at'] && summary['first'] == selected['u']) {
        final summaryId = _journalId('summaries', summary);
        if (summaryId != null) tombs.add(summaryId);
      }
    }
    return commitChanges(source: MemorySource.ownerTyped, expectedVersion: _version,
        dead: tombs, op: MemoryOp(kind: MemoryOpKind.erase));
  }

  /// [old] erased from every layer: its "no longer true" history, conversations, summaries,
  /// personality lines and every saved version of them. Nothing can bring it back.
  Map<String, Object?> _erased(Map<String, Object?> layers, MemoryEntry old) {
    final needle = _needles(old.value, old.subject);
    final values = {old.value, ..._previousValues(old.subject)};
    final denies = {for (final v in values) sync.fact(old.subject, v)};
    final marks = {for (final v in values) ...sync.erasureMarks(old.subject, v)};
    final span = old.evidence;
    final liveEpisodes = (layers['episodes'] as List? ?? const []).whereType<Map>();
    final sourced = span == null ? const <Map>[] :
        liveEpisodes.where((row) => row['turnId'] == span.turnId).toList();
    final neighbors = span == null ? const <MemoryEntry>[] : _entries.values
        .where((entry) => entry.id != old.id && entry.evidence?.turnId == span.turnId).toList();

    Map<String, Object?>? keepIndependentSource(Object? row) {
      if (span == null || sourced.length != 1 || !identical(sourced.single, row) || neighbors.isEmpty) return null;
      final source = sourced.single;
      if (!const {'ownerVoice', 'ownerTyped'}.contains(source['source']) ||
          !source.keys.every(const {'at', 'u', 'h', 'source', 'turnId', 'rootTurnId'}.contains)) return null;
      final text = source['u'], reply = source['h'];
      if (text is! String || reply is! String || span.start >= span.end ||
          span.end > text.length || text.substring(span.start, span.end) != old.value) return null;
      for (final neighbor in neighbors) {
        final proof = neighbor.evidence!;
        if (proof.start >= proof.end || proof.end > text.length ||
            (proof.start < span.end && span.start < proof.end) ||
            text.substring(proof.start, proof.end) != neighbor.value) return null;
      }

      // Preserve offsets for independently cited words in this same owner
      // turn. A changed row has a new journal ID; _encode tombstones the old
      // ID and carries the broad Forget guards for old devices and backups.
      final remaining = text.replaceRange(span.start, span.end, ''.padLeft(span.end - span.start));
      final safeReply = _hit(reply, needle) || _deniedRow(reply, denies, marks, false) ? '' : reply;
      final kept = <String, Object?>{for (final e in source.entries) '${e.key}': e.value,
        'u': remaining, 'h': safeReply};
      return _hit(kept.values.join(' '), needle) || _deniedRow(kept, denies, marks, false) ? null : kept;
    }

    Object? scrub(Object? v, {bool liveHistory = false}) {
      if (v is List) {
        return [
          for (final x in v)
            if ((liveHistory ? keepIndependentSource(x) : null) case final Map<String, Object?> kept)
              kept
            else if (x is Map && x.values.any((y) => y is List))
              scrub(x)
            else if (x is List)
              scrub(x)
            else if (x is Map && x['subject'] is String && x['value'] is String)
              ...[if (x['subject'] != old.subject) x]
            else if (!_hit(x is Map ? x.values.join(' ') : x, needle) &&
                !_deniedRow(x, denies, marks, false))
              x,
        ];
      }
      if (v is Map) {
        return {
          for (final e in v.entries) '${e.key}': e.value is String && _hit(e.value, needle)
              ? '(forgotten)'
              : scrub(e.value, liveHistory: identical(v, layers) && e.key == 'episodes'),
        };
      }
      return v;
    }

    final out = Map<String, Object?>.from(scrub(layers) as Map);
    out['past'] = [
      for (final p in (out['past'] is List ? out['past'] as List : const []))
        if (!(p is Map && p['subject'] == old.subject)) p,
    ];
    return out;
  }

  // Build deletion evidence from one verified snapshot. Do not retire facts
  // first or leave undo and history in a second, interruptible commit.
  Future<String?> clearSnapshot(MemorySource source) async {
    final denies = <String>{};
    final marks = <String>{};
    final ids = <String>{};
    void collect(Object? value) {
      if (value is List) {
        for (final child in value) { collect(child); }
      } else if (value is Map) {
        final subject = value['subject'], text = value['value'];
        if (subject is String && text is String) {
          denies.add(sync.fact(subject, text));
          marks.addAll(sync.erasureMarks(subject, text));
          if (value['id'] is String) ids.add(value['id'] as String);
        }
        for (final kind in sync.journalKinds) {
          final rows = value[kind];
          if (rows is! List) continue;
          for (final row in rows.whereType<Map>()) {
            try {
              ids.add(sync.journalRow(kind, row)['id'] as String);
            } on FormatException {
              // Legacy local-only records have no portable ID.
            }
          }
        }
        for (final child in value.values) { collect(child); }
      }
    }
    collect(_layers);
    return commitChanges(
      erase: _entries.keys.toList(), layers: const {}, source: source,
      forgotten: denies, dead: ids, wiped: marks, expectedVersion: _version,
      op: MemoryOp(kind: MemoryOpKind.clear),
    );
  }

  /// One write for many changes, after the owner's yes (or their Always allow): memories
  /// to add or update ([upserts]: subject, value, kind, source) and subjects to forget.
  /// [forget] (tidy's repeats) moves the value to [past] with its dates; [erase] (the owner's
  /// "forget") removes it from every layer. Null when saved.
  Future<String?> commitChanges({
    List<({String subject, String value, MemoryKind kind, String source})> upserts = const [],
    List<String> forget = const [],
    List<String> erase = const [],
    Map<String, Object?>? layers,
    required MemorySource source,
    Map<String, ({String id, int updated})> adopt = const {},
    int? expectedVersion,
    HistoryRangeReview? historyRangeReview,
    TidyStoreReview? tidyReview,
    ({String? era, Map<String, ({String id, int version})?> facts})? observedFacts,
    Future<bool> Function()? stillLearning,
    Set<String> forgotten = const {},
    Set<String> dead = const {},
    Set<String> wiped = const {},
    bool undoable = false,
    MemoryOp? op,
    Iterable<String> ack = const [],
  }) async {
    if (!_owner(source)) return 'Only you can change my memory.';
    if (await _damaged()) return 'My memory file was damaged, so nothing changed.';
    const noticedChanged = 'That memory changed before I could save the correction. Nothing was changed.';
    const switchedOff = 'Learning is unavailable or switched off, so I did not save that.';
    final backend = _backend;
    if (historyRangeReview != null && (!identical(historyRangeReview._owner, this) ||
        !historyRangeReview._used || !identical(dead, historyRangeReview._ids) ||
        op?.kind != MemoryOpKind.erase)) return _rangeChanged;
    if (tidyReview != null && (!identical(tidyReview._owner, this) || op?.kind != MemoryOpKind.fold ||
        historyRangeReview != null || observedFacts != null)) return tidyChanged;
    for (var attempt = 0; attempt < casRetries; attempt++) {
      BackendSnapshot? reviewed;
      if (historyRangeReview != null) {
        if (HaleyExperience.locked || backend is! CheckedMemoryBackend) return _rangeChanged;
        final read = await backend.loadChecked();
        if (HaleyExperience.locked || !_checkedHistorySnapshot(read) ||
            read.version != historyRangeReview._version || read.stamp != historyRangeReview._stamp ||
            !_apply(read)) return _rangeChanged;
        reviewed = read;
      } else if (tidyReview != null) {
        if (HaleyExperience.locked) return tidyChanged;
        if (backend is CheckedMemoryBackend) {
          final read = await backend.loadChecked();
          if (HaleyExperience.locked || !_checkedHistorySnapshot(read) ||
              read.version != tidyReview.version || read.stamp != tidyReview._stamp ||
              !_apply(read)) return tidyChanged;
          reviewed = read;
        } else if (!await _reload() || HaleyExperience.locked || _version != tidyReview.version) {
          return tidyChanged;
        }
      } else if (observedFacts != null && backend is CheckedMemoryBackend) {
        final read = await backend.loadChecked();
        if (!_checkedHistorySnapshot(read) || !_apply(read)) return _unavailable();
        reviewed = read;
      } else if (!await _reload()) {
        return _unavailable();
      }
      if (observedFacts != null) {
        if (_shadowEra != observedFacts.era) return noticedChanged;
        for (final target in observedFacts.facts.entries) {
          final before = target.value;
          final now = _entries[_norm(target.key)];
          if (before == null ? now != null : now?.id != before.id || now?.version != before.version) {
            return noticedChanged;
          }
        }
      }
      final sourceVersion = _version;
      // A replay of an op this store already applied: done, nothing changes.
      if (op != null && _outbox.replays(op)) return null;
      if (expectedVersion != null && expectedVersion != _version) return 'Memory changed during sync. Try again.';
      final had = Map<String, MemoryEntry>.of(_entries);
      final next = Map<String, MemoryEntry>.of(_entries);
      var nextLayers = layers ?? _layers;
      var floor = _floor;
      final stamp = _clock();
      for (final f in forget) {
        final old = next.remove(_norm(f));
        if (old == null) continue;
        nextLayers = _withPast(nextLayers, old, stamp);
        floor = max(floor, old.version + 1);
      }
      final erased = <MemoryEntry>[];
      for (final f in erase) {
        final old = next.remove(_norm(f));
        if (old == null) continue;
        // Exact retired-fact tombstones already cover the reviewed source.
        // Do not turn a restore or peer replay into a new text-wide purge.
        if (dead.contains(old.id) && forgotten.contains(sync.fact(old.subject, old.value)) &&
            !sync.erasureMarks(old.subject, old.value).any(wiped.contains)) {
          floor = max(floor, old.version + 1);
          continue;
        }
        if (op?.kind != MemoryOpKind.clear) nextLayers = _erased(nextLayers, old);
        floor = max(floor, old.version + 1);
        erased.add(old);
      }
      for (final u in upserts) {
        final s = _norm(u.subject);
        final v = _value(u.value);
        if (v.length > maxValue) return 'That fact is too long. Nothing was saved.';
        if (s.isEmpty || s.length > maxSubject || v.isEmpty) continue;
        if (_permissionish.hasMatch('$s $v')) continue;
        final old = next[s];
        final identity = adopt[s];
        final mark = sync.fact(s,v);
        if (_denied.contains(mark) || forgotten.contains(mark) || _dead.contains(identity?.id) || dead.contains(identity?.id)) {
          return 'I have already forgotten that fact.';
        }
        if (old != null && old.value == v && (identity == null || old.id == identity.id)) continue;
        if (old == null && next.length >= maxEntries) return 'My memory is full. Forget something first.';
        if (old != null) nextLayers = _withPast(nextLayers, old, stamp);
        final ver = max(floor, old?.version ?? 0) + 1;
        next[s] = MemoryEntry(identity?.id ?? old?.id ?? _id(), u.kind, s, v, ver, identity?.updated ?? stamp, source: u.source,
            evidence: upserts.length == 1 && op != null && op.spans.length == 1 &&
                    op.spans.single.turnId == op.turnId && identity == null
                ? op.spans.single : null);
        floor = ver;
      }
      if (dead.isNotEmpty) {
        final deadJournal = _journalTombs({..._dead, ...dead});
        if (deadJournal.isNotEmpty) {
          nextLayers = {for (final e in nextLayers.entries)
            e.key: _withoutDeadJournal(e.key, e.value, deadJournal)};
        }
      }
      if (forgotten.isNotEmpty || wiped.isNotEmpty) {
        nextLayers = _filteredLayers(nextLayers, {..._denied, ...forgotten}, {..._wiped, ...wiped});
      }
      final encoded = _encode(next, floor, nextLayers, erased: erased, forgotten: forgotten,
          dead: dead, wiped: wiped, op: op, ack: ack);
      if (historyRangeReview != null && HaleyExperience.locked) return _rangeChanged;
      if (tidyReview != null && HaleyExperience.locked) return tidyChanged;
      if (stillLearning != null && !await stillLearning()) return switchedOff;
      if (_version != sourceVersion) {
        if (historyRangeReview != null) return _rangeChanged;
        if (tidyReview != null) return tidyChanged;
        continue;
      }
      final r = reviewed == null
          ? await _backend.commit(sourceVersion, encoded)
          : await (backend as CheckedMemoryBackend).commitChecked(reviewed, encoded);
      switch (r.status) {
        case BackendStatus.ok:
          _apply(r);
          if (expectedVersion == null || const {MemoryOpKind.fold, MemoryOpKind.clear, MemoryOpKind.retire,
              MemoryOpKind.remember, MemoryOpKind.correct, MemoryOpKind.erase}.contains(op?.kind)) onLocalChange?.call();
          if (!_scratch) {
            for (final e in erased) {
              _tellForgotten(e.value, e.subject);
            }
          }
          if (undoable && upserts.length == 1) {
            final s = _norm(upserts.single.subject), v = _value(upserts.single.value);
            if (had[s]?.value != v && next[s]?.value == v) HaleyUndo.instance.did(() => _memoryBack(s, v, had[s]));
          }
          return null;
        case BackendStatus.conflict:
          if (historyRangeReview != null || tidyReview != null) {
            await _reload();
            return historyRangeReview != null ? _rangeChanged : tidyChanged;
          }
          continue;
        case BackendStatus.busy:
          return 'My memory is busy in another window, so nothing changed. Try again.';
        case BackendStatus.locked:
          return 'I can not use my memory while the phone is locked. Nothing changed.';
        case BackendStatus.tooLarge:
          return 'That would make my memory too large, so nothing changed.';
        default:
          await _reload();
          return 'I could not save that, so nothing changed.';
      }
    }
    return 'My memory kept changing while I tried, so nothing changed. Try again.';
  }

  /// Memory v2 S1 shadow writer: copies pending ops into [log], then drops them
  /// from the outbox in a second commit that records no op of its own. A crash in
  /// between only repeats an append the log ignores. Returns how many moved.
  Future<int> drainTo(MemoryLog log) async {
    if (await _damaged() || !await _reload()) return 0;
    final ops = List.of(_outbox.pending);
    if (ops.isEmpty) return 0;
    // An erase reaches rows already in the log before its own op lands there.
    final ids = <String>{}, subjects = <String>{}, marks = <String>{}, denies = <String>{}, deadJournal = <String>{};
    for (final op in ops) {
      for (final d in op.delta) {
        switch (d['t']) {
          case 'erase':
            ids.add(d['id'] as String);
            subjects.add(d['s'] as String);
            marks.addAll(List<String>.from(d['m'] as List));
          case 'wipe':
            marks.addAll(List<String>.from(d['m'] as List));
          case 'deny':
            denies.addAll(List<String>.from(d['h'] as List));
          case 'dead':
            deadJournal.addAll(_journalTombs(List<String>.from(d['ids'] as List)));
        }
      }
    }
    if (subjects.isNotEmpty || marks.isNotEmpty || denies.isNotEmpty || deadJournal.isNotEmpty) {
      final replace = <String, Map<String, Object?>>{};
      for (final row in await log.readAll()) {
        final op = MemoryOp.fromJson(row['op'] as Map);
        final clean = _scrubOp(op, ids, subjects, marks, denies, deadJournal);
        if (clean != null) replace[row['id'] as String] = {'id': row['id'], 'at': row['at'], 'op': clean.toJson()};
      }
      if (replace.isNotEmpty) await log.rewrite(replace);
    }
    await log.append([for (final op in ops) {'id': op.id, 'at': op.at, 'op': op.toJson()}]);
    // Acknowledge exactly the delta versions logged: an op a Forget scrubbed
    // meanwhile keeps its newer version pending and is logged again next drain.
    final moved = {for (final op in ops) op.id: MemoryOutbox.deltaDigest(op)};
    for (var attempt = 0; attempt < casRetries; attempt++) {
      if (!await _reload()) return 0;
      final count = _outbox.pending.where((op) => moved[op.id] == MemoryOutbox.deltaDigest(op)).length;
      if (count == 0) return 0; // none of these exact versions are still pending
      final r = await _backend.commit(_version, _encode(_entries, _floor, _layers, drained: moved));
      if (r.status == BackendStatus.ok) {
        _apply(r);
        return count;
      }
      if (r.status != BackendStatus.conflict) return 0;
    }
    return 0;
  }

  /// Re-reads the store; false when it can not be used now.
  Future<bool> refresh() async => !await _damaged() && await _reload();

  static final _historyTurnId = RegExp(r'^[0-9a-f]{32}$');
  static final _historyStoreStamp = RegExp(r'^[0-9a-f]{64}$');

  /// Observe the sealed store before producing a deferred history exchange.
  /// A write in between, even at the same version after reset, invalidates it.
  bool get hasCheckedHistoryWriter => _backend is CheckedMemoryBackend;

  /// Existing app turns can pin the last observed era without reading or
  /// transferring a full sealed snapshot on the request start path.
  /// The final checked writer is still authoritative; an older cached era
  /// errs toward not recording, and refreshes from the actual store.
  HistoryWriteFence? pinCurrentHistoryEra(String turnId) {
    final era = _shadowEra;
    if (!hasCheckedHistoryWriter || HaleyExperience.locked || !_historyTurnId.hasMatch(turnId) ||
        era == null || !_historyTurnId.hasMatch(era)) return null;
    return HistoryWriteFence._(this, turnId, _version, null, era);
  }

  Future<HistoryWriteFence?> observeHistoryWrite(String turnId, {
    bool allowBenignWrites = false,
    String? expectedEra,
  }) async {
    final backend = _backend;
    if (backend is! CheckedMemoryBackend || HaleyExperience.locked ||
        !_historyTurnId.hasMatch(turnId)) return null;
    final read = await backend.loadChecked();
    final stamp = read.stamp;
    if (HaleyExperience.locked || !_checkedHistorySnapshot(read) || stamp == null) return null;
    String? era;
    if (allowBenignWrites && read.payload != null) {
      try {
        // Only the opaque destruction era is retained. Decode without
        // installing a stale snapshot into the active memory object.
        final raw = (jsonDecode(read.payload!) as Map)['shadowEra'];
        if (raw is String && _historyTurnId.hasMatch(raw)) era = raw;
      } on Object {
        return null;
      }
    }
    if (expectedEra != null && expectedEra != era) return null;
    return HistoryWriteFence._(this, turnId, read.version, stamp, era);
  }

  bool _matchesHistoryFence(HistoryWriteFence fence, BackendSnapshot current) {
    if (!_checkedHistorySnapshot(current)) return false;
    if (fence._stamp != null && current.version == fence._version && current.stamp == fence._stamp) return _apply(current);
    return fence._sameEra != null && _apply(current) && _shadowEra == fence._sameEra;
  }

  Future<bool> stillMatchesHistory(HistoryWriteFence fence) async {
    final backend = _backend;
    if (!identical(fence._owner, this) || backend is! CheckedMemoryBackend || HaleyExperience.locked) return false;
    final read = await backend.loadChecked();
    return !HaleyExperience.locked && _matchesHistoryFence(fence, read);
  }

  static bool _checkedHistorySnapshot(BackendSnapshot read) =>
      (read.status == BackendStatus.empty || read.status == BackendStatus.ok && read.payload != null) &&
      read.version >= 0 && _historyStoreStamp.hasMatch(read.stamp ?? '');

  /// Writes [next] as the layers section, after the owner's yes. Facts are untouched.
  /// Null when saved, otherwise what to say.
  /// [update] gets the layers as stored now (re-read on every retry) and returns the new ones.
  Future<String?> commitLayers(Map<String, Object?> Function(Map<String, Object?> current) update, MemorySource source, {bool invalidateShadow = false, MemoryOp? op,
    HistoryWriteFence? historyFence}) async {
    if (!_owner(source)) return 'Only you can change my memory.';
    const changed = 'Memory changed while I answered, so that conversation was not saved.';
    final backend = _backend;
    final episode = op?.kind == MemoryOpKind.episode;
    if (historyFence != null && (!episode || !identical(historyFence._owner, this) ||
        op?.turnId != historyFence._turnId || backend is! CheckedMemoryBackend)) return changed;
    if (await _damaged()) return 'My memory file was damaged, so nothing changed.';
    for (var attempt = 0; attempt < casRetries; attempt++) {
      BackendSnapshot? reviewed;
      if (historyFence != null) {
        if (HaleyExperience.locked) return null;
        final current = await (backend as CheckedMemoryBackend).loadChecked();
        if (HaleyExperience.locked) return null;
        if (!_matchesHistoryFence(historyFence, current)) return changed;
        reviewed = current;
      } else if (!await _reload()) {
        return _unavailable();
      }
      // Episode ids are derived from a trusted turn, not the time a completion
      // was delivered. First accepted completion wins. Keep its receipt even if
      // rolling history or Forget later removes the row.
      if (episode && _outbox.isApplied(op!.id)) return null;
      final nextLayers = update(_layers);
      if (episode && identical(nextLayers, _layers)) return null;
      // This operation appends exactly one completed exchange. If the new
      // length did not grow and the new turn is present, old full rows rolled off.
      final before = _layers['episodes'], after = nextLayers['episodes'];
      final rolled = episode && before is List && after is List &&
          after.isNotEmpty && after.length <= before.length &&
          after.last is Map && (after.last as Map)['turnId'] == op!.turnId;
      final encoded = _encode(_entries, _floor, nextLayers, invalidateShadow: invalidateShadow,
          op: op, historyRolled: rolled);
      if (episode && HaleyExperience.locked) return null;
      final r = reviewed == null
          ? await _backend.commit(_version, encoded)
          : await (backend as CheckedMemoryBackend).commitChecked(reviewed, encoded);
      switch (r.status) {
        case BackendStatus.ok:
          _apply(r);
          onLocalChange?.call();
          return null;
        case BackendStatus.conflict:
          // Never rebase an old answer after erase/restore/reset (or any other
          // write) when its original store observation no longer matches.
          if (reviewed != null && historyFence?._sameEra == null) {
            await _reload();
            return changed;
          }
          continue; // the next checked snapshot must still be in the observed era
        case BackendStatus.busy:
          return 'My memory is busy in another window, so nothing changed. Try again.';
        case BackendStatus.locked:
          return 'I can not use my memory while the phone is locked. Nothing changed.';
        case BackendStatus.tooLarge:
          return 'That would make my memory too large, so nothing changed.';
        default:
          await _reload();
          return 'I could not save that, so nothing changed.';
      }
    }
    return 'My memory kept changing while I tried, so nothing changed. Try again.';
  }

  /// Whether the store is damaged now. Her screen and the card each hold one of these: a reset on
  /// one is seen by the other here, instead of after a restart.
  Future<bool> _damaged() async {
    if (!_broken) return false;
    _broken = false;
    if (!await _reload()) _broken = true;
    return _broken;
  }

  /// Re-reads the store. False when it can not be used this turn; [_broken]
  /// is set only for a store that is genuinely unreadable or unparseable.
  Future<bool> _reload() async {
    final r = await _backend.load();
    _deviceLocked = r.status == BackendStatus.locked;
    if (r.status != BackendStatus.ok) _shadowEra = null;
    switch (r.status) {
      case BackendStatus.empty:
        _apply(r);
        return true;
      case BackendStatus.ok:
        if (!_apply(r)) {
          _shadowEra = null;
          _broken = true;
          return false;
        }
        return true;
      case BackendStatus.unreadable:
        _broken = true;
        _pending = null;
        return false;
      default:
        return false; // busy or transient: refuse this turn, keep state
    }
  }

  /// Replaces RAM state with a snapshot. False if the payload does not parse.
  bool _apply(BackendSnapshot r) {
    final entries = <String, MemoryEntry>{};
    var floor = 0;
    Map<String, Object?> layers = const {};
    var denied = <String>{}, dead = <String>{}, wiped = <String>{};
    var outbox = MemoryOutbox();
    String? shadowEra, clearLineage;
    var historyRolled = false;
    if (r.status == BackendStatus.ok) {
      try {
        final j = SealedFactText.decode(r.payload!);
        denied = Set<String>.from(j['denied'] ?? const []);
        dead = Set<String>.from(j['dead'] ?? const []);
        wiped = Set<String>.from(j['wiped'] ?? const []);
        outbox = MemoryOutbox.fromJson(j['outbox']);
        clearLineage = j['clearLineage'] as String?;
        historyRolled = j[_localHistoryRollover] == true;
        if (clearLineage != null && !RegExp(r'^[0-9a-f]{32}$').hasMatch(clearLineage)) {
          throw const FormatException('clear lineage');
        }
        final era = j['shadowEra'];
        if (era is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(era)) shadowEra = era;
        final schema = j['schema'];
        if (schema != 1 && schema != 2) throw const FormatException('schema');
        final list = j['entries'] as List;
        if (list.length > maxEntries) throw const FormatException('too many entries');
        for (final e in list) {
          final m = MemoryEntry.fromJson(e as Map<String, dynamic>);
          if (m.subject.length > maxSubject || m.value.length > maxValue) throw const FormatException('entry too large');
          entries[m.subject] = m;
          floor = max(floor, m.version);
        }
        final st = j['layers'];
        if (st != null && st is! Map) throw const FormatException('layers');
        if (st is Map) layers = Map<String, Object?>.from(st);
        if (schema == 1) {
          // Legacy per-subject tombstones fold into one number; the subjects are dropped at the next write.
          for (final v in (j['tombstones'] as Map<String, dynamic>).values) {
            floor = max(floor, v as int);
          }
        } else {
          floor = max(floor, j['floor'] as int);
        }
      } catch (_) {
        return false;
      }
    }
    if (entries.length != _entries.length || entries.entries.any((e) => _entries[e.key]?.version != e.value.version)) {
      _epoch++;
    }
    _entries
      ..clear()
      ..addAll(entries);
    _denied = denied;
    _dead = dead;
    _wiped = wiped;
    _outbox = outbox;
    _shadowEra = shadowEra;
    _clearLineage = clearLineage;
    _historyRolled = historyRolled;
    _floor = floor;
    _layers = layers;
    _version = r.version;
    return true;
  }
}
