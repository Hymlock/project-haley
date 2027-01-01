import 'dart:async';

import 'package:flutter/foundation.dart';

import 'haley_approvals.dart';
import 'haley_document_tools.dart' show HaleyDocumentTools;
import 'haley_message_route.dart';
import 'haley_name_match.dart';

/// What the owner's words say to a question that takes a yes or a no.
enum HaleyReply {
  yes,

  /// "Yes, and don't ask again."
  always,
  no;

  static const _filler = 'please|haley|thanks|thank you|now|it|that|this|them|these|those|all|all right|alright|right|then|just|for me|perfect|great|good'
      '|the (?:files?|folders?|documents?|copy|text|message|email|reply|change|photos?|pictures?)';
  static const _yes = 'yes|yeah|yep|yup|sure|sure thing|ok|okay|confirm|confirmed|correct|right|thats (?:right|it|fine|good|correct)|of course|absolutely|definitely'
      '|go ahead|go for it|do it|do that|please do|sounds good'
      // Said as people say them (review Dec 30, #18): each is still only a yes when it is the whole answer.
      '|alright|all right|that works|that works for me|works for me|sounds great|sounds right|yes please'
      '|(?:yes )?(?:im|i am) sure|(?:yes )?(?:im|i am) certain|for sure|lets do it';
  static const _no = 'no|nope|nah|no way|cancel|stop|dont|do not|never ?mind|not now|not yet|later|dismiss|forget it|skip it'
      '|leave (?:it|them|that)(?: (?:alone|off|be|as it is|as it was|out|there))?';
  // Backing out, as people say it (review Dec 30, #9 and #18: "actually, never mind" was read back
  // as the text of a message). Each is only an answer when it is the whole of what was said, so
  // "actually, send it" and "wait, do it" stay what they say.
  static final _backOut = RegExp('^(?:(?:$_filler) )*(?:actually (?:no|nope|never ?mind|cancel(?: that| it)?|forget it|dont|not now|scratch that)'
      '|i (?:have |ve )?changed my mind|changed my mind|scratch that|forget (?:about )?(?:it|that)|no thanks|no thank you'
      '|dont do (?:it|that)|please dont|no dont|abort)(?: (?:$_filler))*\$');
  // Softer ones that could also be the words of a message ("not today", "hold on"): not read as a
  // no where the owner is dictating text.
  static final _holdOff = RegExp('^(?:(?:$_filler) )*(?:wait|hold on|hang on|hold it|not really|i dont think so|let me think(?: about it)?'
      '|not right now|not today|maybe later)(?: (?:a (?:sec|second|minute|moment)))?(?: (?:$_filler))*\$');
  static final _never = RegExp(
      '^(?:(?:$_filler) )*(?:$_yes)(?: (?:$_yes|$_filler))*(?: and)? (?:dont|do not|never|no need to|stop) (?:ask|asking|check|checking)(?: me)?(?: about (?:it|that|this))?(?: again| next time| any ?more)?\$'
      '|^(?:(?:$_yes) )?(?:and )?always(?: (?:allow|do))?(?: (?:it|that|this))?\$');

  static String plain(String said) => said
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim()
      .replaceFirst(RegExp(r'^(?:(?:um|uh|oh|well|hey) )+'), '');

  /// The one reading of a yes and a no (audit finding 4: nineteen places each had their own). The
  /// whole of what was said must be the answer: "yes, and play some music" and "cancel my alarm" are
  /// new requests. [verbs] are the question's own, "send" for a message: a yes that names what
  /// another question would do is not a yes to this one.
  /// [holdOff]: "wait", "not today" and the like count as a no; off where the answer is the text of
  /// a message.
  static HaleyReply? read(String said, {Set<String> verbs = const {}, bool holdOff = true}) {
    final t = plain(said);
    if (t.isEmpty || t.length > 80) return null;
    final own = verbs.isEmpty ? '' : '|${verbs.map(RegExp.escape).join('|')}';
    final keep = verbs.contains('keep') ? '' : '|keep (?:it|them|that|those)';
    final always = _never.hasMatch(t) ||
        own.isNotEmpty && RegExp('^(?:(?:$_yes) )*always (?:${own.substring(1)})(?: (?:$_filler))*\$').hasMatch(t);
    if (always) return HaleyReply.always;
    if (RegExp('^(?:(?:$_filler) )*(?:$_no$keep)(?: (?:$_no$keep|$_filler|send|save|delete|upload|open|do$own))*\$').hasMatch(t)) return HaleyReply.no;
    if (_backOut.hasMatch(t) || holdOff && _holdOff.hasMatch(t)) return HaleyReply.no;
    if (RegExp('^(?:(?:$_filler) )*(?:$_yes$own)(?: (?:$_yes$own|$_filler))*\$').hasMatch(t)) return HaleyReply.yes;
    return null;
  }

  static bool isYes(String said, {Set<String> verbs = const {}}) {
    final r = read(said, verbs: verbs);
    return r == HaleyReply.yes || r == HaleyReply.always;
  }

  static bool isNo(String said, {Set<String> verbs = const {}, bool holdOff = true}) =>
      read(said, verbs: verbs, holdOff: holdOff) == HaleyReply.no;
}

/// A question of hers that waits for the owner.
class HaleyQuestion {
  HaleyQuestion._(this.owner, this.id, this._waiting, this._drop, this.verbs, this.always, this.keeps, this.free, this.dropOnOtherRequest, this._shown);

  /// Who asked: 'texting', 'documents'. A newer question of the same one replaces the older itself.
  final String owner;
  final int id;
  final bool Function() _waiting;
  final void Function() _drop;
  final Set<String> verbs;

  /// The HaleyApprovals feature a "don't ask again" turns on; null: this one is asked every time.
  final String? always;

  /// The feature reads and keeps its own "don't ask again".
  final bool keeps;

  /// It is answered with words ("what should it say?") or its own choices, not a yes.
  final bool free;

  /// A fresh unrelated request invalidates this review instead of leaving a hidden yes armed.
  final bool dropOnOtherRequest;
  final void Function()? _shown;

  bool get waiting => _waiting();
}

/// The one question she is waiting on (audit finding 4). What a yes does stays with the feature that
/// asked. Here is what all of them share: the newest question is the only one a yes can answer,
/// every question has the same words and buttons, and the owner can have any of them not asked again.
class HaleyQuestions {
  HaleyQuestions();
  static final instance = HaleyQuestions();

  static const yesWords = 'Yes', alwaysWords = "Yes, don't ask again", noWords = 'No';

  /// She says what she is about to do, and does it; used by whoever runs [answeringItself].
  static const _auto = #haleyQuestionAuto;

  int _made = 0;
  HaleyQuestion? _now, _itself;
  String? _note;
  final _changed = ValueNotifier<int>(0);

  /// For the screen to draw the buttons again.
  ValueListenable<int> get changed => _changed;

  HaleyQuestion? get current {
    final q = _now;
    if (q != null && !q.waiting) _now = null;
    return _now;
  }

  /// What can be tapped now, on the card and on her screen: the names to pick from, or yes and no.
  static List<String> get choices {
    final names = HaleyNameMatch.instance.choices;
    if (names.isNotEmpty) return names;
    final who = HaleyMessageRoute.choices;
    return who.isNotEmpty ? who : instance.buttons;
  }

  /// Which question those belong to: a button of one since replaced does nothing.
  static Object get choicesOf => (HaleyNameMatch.instance.questionId, instance.current?.id);

  List<String> get buttons {
    final q = current;
    if (q == null || q.free) return const [];
    return [yesWords, if (q.always != null) alwaysWords, noWords];
  }

  /// [words] end in a question that now waits. Any older question is dropped, so the owner's yes can
  /// only mean this one. With this one always allowed, [quiet] is what is said instead, and the one
  /// who asked is answered yes straight after: the checks of who and what are the same.
  String ask(String owner, String words,
      {required bool Function() waiting,
      required void Function() drop,
      Set<String> verbs = const {},
      String? always,
      bool keeps = false,
      bool free = false,
      bool dropOnOtherRequest = false,
      String? quiet,
      void Function()? shown}) {
    // A step of a queue is answered on its own card.
    if (Zone.current[HaleyDocumentTools.turnKey] != null) return words;
    assert(always == null || HaleyApprovals.feature(always) != null, 'no such approval: $always');
    final before = current;
    final q = _now = HaleyQuestion._(owner, ++_made, waiting, drop, verbs, always, keeps, free, dropOnOtherRequest, shown);
    if (before != null && before.owner != owner) before._drop();
    _itself = null;
    _changed.value++;
    if (always == null || keeps || Zone.current[_auto] != true || !HaleyApprovals.instance.isAlways(always)) return words;
    _itself = q;
    return quiet ?? quieten(words);
  }

  /// [words] without their question: "To Sam: \"hi\". Send it?" is then only what is about to be done.
  static String quieten(String words) {
    var w = words.trim().replaceFirst(RegExp(r' ?Say yes\b[^.?!]*[.?!]?$'), '').trim();
    final end = RegExp(r'(?:^|(?<=[.!?:"”] ))(?:Send (?:it|them)|Shall I|Want me to|Do you want)[^.!?]*\?$').firstMatch(w);
    if (end != null) w = w.substring(0, end.start).trim();
    return w.endsWith('?') ? '${w.substring(0, w.length - 1)}.' : w;
  }

  /// Runs one turn in which an always-allowed question is answered by [takeItself].
  static T answeringItself<T>(T Function() turn) => runZoned(turn, zoneValues: {_auto: true});

  bool get hasItself => _itself != null && identical(_itself, current);

  /// True when the question just asked is always allowed: the caller now answers it with a yes.
  bool takeItself() {
    final q = _itself;
    _itself = null;
    if (q == null || !identical(q, current)) return false;
    q._shown?.call();
    return true;
  }

  /// Some reviewed actions must not leave a hidden confirmation behind a new request.
  /// Early command paths which do not call [heard] use this same check.
  void dropOnUnrelated(String said) {
    final q = current;
    if (q != null && q.dropOnOtherRequest && !q.free &&
        HaleyReply.read(said, verbs: q.verbs) == null) clear();
  }

  /// The owner's words as the waiting question reads them: a plain "yes" or "no" however it was said,
  /// with "don't ask again" kept; anything else is given back as it is.
  Future<String> heard(String said) async {
    final q = current;
    if (q == null || q.free) return said;
    switch (HaleyReply.read(said, verbs: q.verbs)) {
      case null:
        if (q.dropOnOtherRequest) clear();
        return said;
      case HaleyReply.no:
        return 'no';
      case HaleyReply.yes:
        return 'yes';
      case HaleyReply.always:
        if (q.keeps) return said;
        final f = q.always == null ? null : HaleyApprovals.feature(q.always!);
        _note = f == null
            ? 'I will still ask about that each time.'
            : await HaleyApprovals.instance.setAlways(f.id, true)
                ? 'I won\'t ask before ${f.label} again. Say "ask me again before ${f.cues.first}" to change that.'
                : 'I could not keep that choice, so I will ask next time.';
        return 'yes';
    }
  }

  /// What to add to the reply about the choice just kept, once.
  String? takeNote() {
    final n = _note;
    _note = null;
    return n;
  }

  /// The phone locked, or the conversation is over.
  void clear() {
    final q = _now;
    _now = _itself = null;
    _note = null;
    if (q != null && q.waiting) q._drop();
    _changed.value++;
  }
}
