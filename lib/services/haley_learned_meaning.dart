// Learned meaning (owner, Dec 9 06:11 EST: "remembering it as the pattern for next time").
// "Open my photos" can mean the phone's gallery or Haley's own pictures; "my music" and
// "my recordings" the same. The first time Haley asks which one, once. The owner's pick is
// remembered for those words through HaleyNameMatch (the same remembered picks as names
// of shortcuts, contacts and files), so next time it just opens. "No, I meant the gallery"
// right after changes it, and "forget what my photos means" clears it.
// Each choice runs as an ordinary request through the same list of answerers, so it
// means exactly what the owner would get by saying it in full.
// Since Dec 9 (learning layer v3) the pick is kept by HaleyExperience: the owner's answer to
// "I will remember your answer" is consent for that turn and option, and the lesson is kept
// only once the place actually opened. Older remembered picks come back as suggestions
// ("..., like before?") until the owner picks one again.
import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_name_match.dart';
import 'haley_route_choice.dart';

typedef MeaningRoute = Future<HaleyTurnResult?> Function(String request);

final class HaleyLearnedMeaning {
  HaleyLearnedMeaning({
    HaleyNameMatch? names,
    HaleyExperience? experience,
    DateTime Function()? clock,
    this.onChoice,
  })
      : _names = names ?? HaleyNameMatch.instance,
        _experience = experience ?? HaleyExperience.instance,
        _clock = clock ?? DateTime.now;

  static final instance = HaleyLearnedMeaning();
  static const kind = 'meaning';

  final HaleyNameMatch _names;
  final HaleyExperience _experience;
  final DateTime Function() _clock;
  static const skillId = 'phone.learned_meaning';
  static String argumentOf(String phrase) => phrase.replaceAll(' ', '_');
  static String? optionOf(String phrase, String label) => haleyMeaningDestinations[phrase]?[label]?.id;
  static String? labelOf(String phrase, String optionId) =>
      haleyMeaningDestinations[phrase]?.entries.where((e) => e.value.id == optionId).firstOrNull?.key;
  int _turns = 0;
  String _newTurn() => 'meaning-${_clock().microsecondsSinceEpoch}-${_turns++}';
  bool _migrated = false;

  /// Older picks (kept by HaleyNameMatch) move once into the learning layer as suggestions;
  /// the old copies are removed only after the import was written and read back.
  Future<void> _migrate() async {
    if (_migrated) return;
    final legacy = <String, String>{};
    for (final phrase in places.keys) {
      final label = await _names.taught(kind, phrase);
      final id = label == null ? null : optionOf(phrase, label);
      if (id != null) legacy[argumentOf(phrase)] = id;
    }
    if (!await _experience.importLegacy(skillId, legacy)) return;
    _migrated = true;
    for (final phrase in places.keys) {
      // Old values are retired only by an unlocked turn: a later one finishes it.
      if (HaleyExperience.locked) {
        _migrated = false;
        return;
      }
      if (await _names.taught(kind, phrase) != null) await _names.forget(kind, phrase);
    }
  }

  /// Optional in-process observation. No listener is installed in production.
  final void Function(HaleyChoiceEvent)? onChoice;

  void _emit(String phrase, HaleyChoiceOutcome outcome, {String? picked}) {
    try {
      onChoice?.call((
        skillId: 'phone.learned_meaning',
        argumentId: phrase.replaceAll(' ', '_'),
        optionId: picked == null ? null : haleyMeaningDestinations[phrase]?[picked]?.id,
        outcome: outcome,
      ));
    } on Object {
      // A diagnostic observer cannot change the underlying action.
    }
  }

  /// Each phrase and its places: the words said back to the owner, and the full request that runs.
  static final places = haleyMeaningRequests;

  static const _aliases = {
    'photos': 'my photos', 'pictures': 'my photos', 'photo gallery': 'my photos', 'pics': 'my photos',
    'music': 'my music', 'songs': 'my music',
    'recordings': 'my recordings', 'voice memos': 'my recordings', 'voice recordings': 'my recordings',
    'notes': 'my notes',
  };

  static final _ask = RegExp(
      r'^(?:open|show|show me|go to|bring up|pull up|look at|see|view|check)(?: me)? my '
      r'(photos|pictures|photo gallery|pics|music|songs|recordings|voice memos|voice recordings|notes)$');
  static final _forget = RegExp(
      r'^(?:forget|clear|reset|unlearn) what (?:my )?(photos|pictures|music|songs|recordings|voice memos|notes) means?$');
  /// "Show my photos from last weekend": the same question, then the place opens with the date said.
  static final _dated = RegExp(
      r'^(?:show|open|find|pull up|bring up|see)(?: me)? (?:my |the )?(?:photos|pictures|pics) (?:from|taken) ((?:last |this )?[a-z0-9 ]{3,30})$');
  static final _meant = RegExp(r'^(?:no[, ]+)?i meant (.{3,40})$');

  ({String phrase, String shown, DateTime at})? _last;

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), "'")
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(RegExp(r'^(?:please|can you|could you)\s+'), '')
      .replaceAll(RegExp(r'[?!.,]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  bool wants(String text) {
    final t = _clean(text);
    if (_ask.hasMatch(t) || _forget.hasMatch(t) || _dated.hasMatch(t)) return true;
    final last = _last;
    return last != null && _meant.hasMatch(t) && _clock().difference(last.at) < const Duration(minutes: 2);
  }

  Future<HaleyTurnResult?> answer(String text, {required MeaningRoute route}) async {
    final t = _clean(text);
    final forget = _forget.firstMatch(t);
    if (forget != null) {
      final phrase = _aliases[forget[1]]!;
      if (HaleyExperience.locked) return HaleyTurnResult('Unlock your phone first, then ask me to forget it.');
      if (_last?.phrase == phrase) _last = null;
      final learned = await _experience.forget(skillId, argumentOf(phrase));
      if (HaleyExperience.locked) return HaleyTurnResult('Unlock your phone first, then ask me to forget it.');
      final old = await _names.forget(kind, phrase);
      final failed = learned == HaleyForgetResult.failed || old == NameForgetResult.failed;
      final forgotten = learned == HaleyForgetResult.forgotten || old == NameForgetResult.forgotten;
      return HaleyTurnResult(failed
          ? 'I could not clear the learned meaning for $phrase. Try again.'
          : forgotten
              ? 'Okay. Next time you say $phrase, I will ask which one you mean.'
              : 'I had not learned a meaning for $phrase yet.');
    }
    final meant = _meant.firstMatch(t);
    final last = _last;
    if (meant != null && last != null &&
        _clock().difference(last.at) < const Duration(minutes: 2) &&
        _ask.firstMatch(t) == null) {
      final options = places[last.phrase]!;
      final said = HaleyNameMatch.splitRemember(meant[1]!);
      final r = await _names.resolve(kind, said.rest.replaceFirst(RegExp(r'^the '), ''), options.keys.toList());
      final pick = r.sure ?? (r.options.length == 1 ? r.options.single : null);
      if (pick == null) return HaleyTurnResult('Did you mean ${options.keys.join(' or ')}?');
      // The choice shown is off at once, and the corrected one is kept like any answer (owner,
      // Dec 9 21:34 EST: answering is the remembering; it can always be changed or corrected).
      final shown = optionOf(last.phrase, last.shown);
      if (shown != null && !HaleyExperience.locked) await _experience.corrected(skillId, argumentOf(last.phrase), shown);
      _emit(last.phrase, HaleyChoiceOutcome.corrected, picked: pick);
      return _run(last.phrase, pick, route, remember: !HaleyExperience.locked && !await _experience.paused);
    }
    final dated = _dated.firstMatch(t);
    final m = _ask.firstMatch(t);
    if (m == null && dated == null) return null;
    final phrase = dated != null ? 'my photos' : _aliases[m![1]]!;
    final when = dated?[1];
    final options = places[phrase]!;
    // Nothing is moved, learned or suggested while the phone is locked.
    if (!HaleyExperience.locked) await _migrate();
    final arg = argumentOf(phrase);
    final p = await _experience.pick(skillId, arg, [for (final l in options.keys) optionOf(phrase, l)!], lowRisk: true);
    final known = p.optionId == null ? null : labelOf(phrase, p.optionId!);
    // Haley's own pick is never evidence: it runs without consent, so it teaches nothing.
    if (p.use == HaleyPickUse.use && known != null) return _run(phrase, known, route, when: when);
    // Paused or locked: she asks, and says nothing about remembering.
    final learning = !HaleyExperience.locked && !await _experience.paused;
    final labels = options.keys.toList();
    if (known != null) labels..remove(known)..insert(0, known);
    final question = _names.ask(kind, phrase, labels, (pick) async {
      _emit(phrase, HaleyChoiceOutcome.selected, picked: pick);
      final r = await _run(phrase, pick, route, when: when, remember: learning);
      _names.did(r.result);
      return r.spoken;
    }, onCancelled: () => _emit(phrase, HaleyChoiceOutcome.cancelled), keep: false);
    _emit(phrase, HaleyChoiceOutcome.needsChoice);
    final asked = known == null ? question : 'Do you mean $known, like before, or ${labels.skip(1).join(' or ')}?';
    final promise = learning ? ' Once it opens, I will remember your answer for "$phrase".' : '';
    return HaleyTurnResult('$asked$promise'
        .replaceFirst('Did you mean', 'Do you mean'));
  }

  /// Runs the place. With [remember] (the owner answered the question that says it will be
  /// remembered, or corrected it; owner, Dec 9 21:34 EST: no separate "remember it") it is kept:
  /// as a lesson only when the route reports `outcome: done` in its typed result; an Android
  /// handoff Haley cannot see finish is kept only as a suggestion for next time.
  Future<HaleyTurnResult> _run(String phrase, String pick, MeaningRoute route, {String? when, bool remember = false}) async {
    _last = (phrase: phrase, shown: pick, at: _clock());
    final request = places[phrase]![pick]!;
    final phoneApp = request.startsWith('open the ');
    final turn = remember && !HaleyExperience.locked ? _newTurn() : null;
    if (turn != null) _experience.consent(turn, skillId, argumentOf(phrase), optionOf(phrase, pick)!);
    // Haley's own library takes a date; the phone's gallery opens at its newest photos.
    final r = when != null && !phoneApp ? (await route('$request from $when') ?? await route(request)) : await route(request);
    final dateNote = when != null && phoneApp ? ' Android does not let me open it at a date, so scroll to $when.' : '';
    final outcome = r == null || r.result?['ok'] == false
        ? HaleyChoiceOutcome.failed
        : switch (r.result?['outcome']) {
            'done' => HaleyChoiceOutcome.done,
            // Only a route that reports it really showed or started the place is done: Haley's
            // own places report it where they render, never from their words.
            _ => HaleyChoiceOutcome.unknown,
          };
    var note = dateNote;
    if (turn != null) {
      final kept = await _experience.observe(turn, skillId, argumentOf(phrase), optionOf(phrase, pick), outcome);
      note += switch (kept) {
        HaleyKept.lesson => ' I will open $pick for "$phrase" from now on.',
        HaleyKept.suggestion => ' Next time I will offer $pick first for "$phrase".',
        HaleyKept.none => switch (outcome) {
            HaleyChoiceOutcome.failed => '',
            HaleyChoiceOutcome.done => ' I could not save that choice.',
            // Nothing opened and she just said so: there is nothing to add.
            _ when r != null && RegExp(r"^I (?:could not|couldn't|cannot|can't)\b").hasMatch(r.spoken) => '',
            _ => ' I cannot tell from here that it opened, so I have not kept it.',
          },
      };
    }
    if (r == null) {
      return HaleyTurnResult('I could not open $pick from here.$note');
    }
    return HaleyTurnResult('${r.spoken}$note', display: r.display, audioPath: r.audioPath, result: r.result);
  }
}
