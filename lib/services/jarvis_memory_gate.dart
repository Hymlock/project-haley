// Owner memory gate for the canonical Jarvis command path.
//
// Jarvis used to keep "remember ..." sentences in plain SharedPreferences
// without asking.
// This gate puts the encrypted OwnerMemory in front of that path:
// * explicit memory commands ("remember my X is Y", "I prefer ...",
//   "change my ...", "forget my ...", "what is my ...") stop here and never
//   reach the model or the plaintext store;
// * a change is read back first and saved only after the owner's standalone
//   "yes" in a fresh turn, inside 60 s, from the same kind of owner turn;
// * statements Jarvis used to auto-save ("my favorite X is Y", "my name is Y")
//   become suggestions only. Nothing is stored until the owner says
//   "keep my X" and then confirms the read-back;
// * free-form "remember that ..." which has no subject is refused. Nothing is saved.
//
// Who spoke matters. processCommand is also fed by proactive suggestions, share
// intents and HUD buttons, so anything not marked as the owner's own voice or
// typing is treated as app text. It can never write or read memory.
//
// Voice read-backs arm only when the speech route proves that the exact
// utterance finished playing (TrackedSpeechPort). Jarvis's current VoiceService
// can not prove that, so a voice write is refused and pointed to the typed
// memory screen, while voice reads still work. A typed read-back arms only
// when the caller reports that it is on screen.
import 'haley_ask.dart';
import 'haley_skill_book.dart';
import 'haley_approvals.dart';
import 'haley_memory.dart' show HaleyMemory;
import 'haley_questions.dart';
import 'haley_standard_commands.dart';
import 'owner_memory.dart';
import 'tracked_speech.dart';

enum JarvisTurnOrigin {
  ownerVoice, ownerTyped, proactive, external, unknown;

  bool get isOwnerInput => this == ownerVoice || this == ownerTyped;
}

final class JarvisMemoryReply {
  const JarvisMemoryReply(this.text, {this.readBackId, this.alreadySpoken = false, this.awaitingYes = false});

  final String text;

  /// Typed read-back: call [JarvisMemoryGate.readBackShown] with this once visible.
  final String? readBackId;

  /// The gate already spoke [text] through the tracked speech port.
  final bool alreadySpoken;

  /// Jarvis should keep listening for the owner's yes.
  final bool awaitingYes;
}

final class JarvisMemoryGate {
  JarvisMemoryGate(this._memory, {
    TrackedSpeechPort? speech, this.speaksLater = false, this.recallPermit,
  }) : _speech = speech; // ignore: prefer_initializing_formals

  final Future<String?> Function()? recallPermit;

  /// The wake card (headless): the read-back goes back as the turn's answer and the card
  /// speaks it. The yes is armed only by [readBackSpoken], which the card sends when its
  /// tracked speech of that exact read-back completed; anything else ([interrupt]) drops it.
  final bool speaksLater;

  final OwnerMemory _memory;
  final TrackedSpeechPort? _speech;
  String? _issued;
  JarvisTurnOrigin? _issuedVia;
  bool _armed = false;
  int _generation = 0;

  static const voiceWriteNeedsScreen =
      'I can only change my memory by voice when I can confirm you heard my question. '
      'Use the typed memory screen instead. Nothing changed.';
  static const noSubject = 'I can remember things like "remember my car is blue". Nothing was saved.';
  static const foreign = 'I only remember things you tell me yourself, not text from apps or suggestions.';
  static const notFinished = 'I had not finished asking, so nothing changed.';

  static bool needsSubject(String words) => _legacyRemember.hasMatch(words) &&
      !HaleyStandardCommands.parks(words) && OwnerMemory.commandOf(words) == MemoryCommand.none &&
      RegExp(r'^(?:remember|keep in mind) (?:this|that|it)[.!?]*$', caseSensitive:false).hasMatch(words.trim());
  static final _legacyRemember = RegExp(r'^(?:remember|note|keep in mind)(?: that)?\s+\S', caseSensitive: false);
  static final _keep = RegExp(r'^keep my (.+?)[.!]?$', caseSensitive: false);
  static final _favorite = RegExp(r'^my (favou?rite .+?) (?:is|are) (.+?)[.!]?$', caseSensitive: false);
  static final _name = RegExp(r'\bmy name is ([^,.!?]{1,60})', caseSensitive: false);

  bool get awaitingAnswer => _issued != null && _memory.awaitingAnswer;
  bool get armed => _armed;

  static bool _isOwner(JarvisTurnOrigin o) => o == JarvisTurnOrigin.ownerVoice || o == JarvisTurnOrigin.ownerTyped;
  static MemorySource _source(JarvisTurnOrigin o) => switch (o) {
        JarvisTurnOrigin.ownerVoice => MemorySource.ownerVoice,
        JarvisTurnOrigin.ownerTyped => MemorySource.ownerTyped,
        _ => MemorySource.appText,
      };

  static final _nameComing = RegExp(
      r"^(?:please )?(?:(?:let me|i.ll|i will|i want to|i.d like to|can i|i.m going to|may i) (?:just )?(?:type|tell|give|say|spell|write|enter)(?: you)?(?: in)? my name(?: in)?(?: for you| to you)?|my name(?: is|.s)|(?:learn|save|remember|ask me) my name|you (?:do not|don.t) know my name)[.!?]*$",
      caseSensitive: false);
  static final _bareName = RegExp(r"^(?:(?:it is|it.s|i am|i.m|that is|that.s) )?([\p{L}][\p{L}'\u2019.-]*(?: [\p{L}][\p{L}'\u2019.-]*){0,3})[.!]?$", caseSensitive: false, unicode: true);
  static final _notName = RegExp(
      r"^(?:a|an|the|my|your|no|not|nope|yes|yeah|ok|okay|never|nothing|what|who|how|when|where|why|which|is|are|do|does|can|could|will|would|open|close|go|show|play|pause|stop|quit|cancel|read|tell|give|take|make|call|text|send|set|start|turn|find|search|pull|put|add|delete|remove|undo|help|more|next|back|good|thank|thanks|hey|hi|hello|haley|that|this|it|i|we|you|please|and|but|tired|sorry|busy|done|fine|hungry)\b",
      caseSensitive: false);
  /// An order of two or three words that begins with the thing: "volume up", "lights off".
  static final _control = RegExp(r'\b(?:up|down|on|off|louder|quieter|brighter|dimmer|higher|lower|please|it|this|that|again|back|next|home)[.!]?$', caseSensitive: false);
  static const askName = 'What is your name?';
  static const unknownName = 'I do not know your name yet. What is it?';

  /// When she asked for the owner's name: the next words may be it.
  static DateTime? _nameAsked;
  static int? _nameTurn;
  static void askedName() {
    _nameAsked = DateTime.now();
    _nameTurn = HaleyAsk.current?.turn;
  }

  static void resetNameForTest() => _nameAsked = null;

  /// The name just given to her question, or null.
  static String? _given(String t) {
    final at = _nameAsked;
    if (at == null || DateTime.now().difference(at) > const Duration(minutes: 2)) return null;
    // Only the very next request: something else was asked for in between.
    final turn = HaleyAsk.current?.turn;
    if (turn != null && _nameTurn != null && turn > _nameTurn! + 1) return null;
    final m = _bareName.firstMatch(t);
    return m == null || _notName.hasMatch(m[1]!) || HaleySkillBook.match(t) != null || HaleyStandardCommands.soundOnly(t) || _control.hasMatch(t) ? null : m[1]!;
  }

  /// Words for this gate that are no command by themselves: a name about to come, or one she asked for.
  static bool aboutName(String said) => _nameComing.hasMatch(said.trim()) || _given(said.trim()) != null;

  /// Null: not a memory turn. Jarvis continues unchanged, but it must not
  /// auto-save facts from it (see the hook notes).
  Future<JarvisMemoryReply?> intercept(String text, JarvisTurnOrigin origin) async {
    final t = text.trim();
    if (t.isEmpty) return null;

    if (awaitingAnswer) {
      if (!_isOwner(origin)) {
        // App text can neither confirm nor cancel, and it is not a memory turn.
        return OwnerMemory.commandOf(t) == MemoryCommand.none && !_looksLikeMemory(t)
            ? null
            : const JarvisMemoryReply(foreign);
      }
      final challenge = _issued;
      final sameRoute = origin == _issuedVia;
      final wasArmed = _armed;
      _clear();
      if (!wasArmed || !sameRoute) {
        _memory.invalidate();
        return const JarvisMemoryReply(notFinished);
      }
      return JarvisMemoryReply(
          await _memory.answer(t, source: _source(origin), dedicatedTurn: true, challenge: challenge));
    }

    final keep = _keep.firstMatch(t);
    if (keep != null && _isOwner(origin)) {
      final prompt = _memory.adoptSuggestion(keep.group(1)!, _source(origin));
      if (prompt != null) return _readBack(prompt, origin);
    }

    final given = _isOwner(origin) ? _given(t) : null;
    if (_isOwner(origin)) _nameAsked = null;
    if (given == null && _isOwner(origin) && _nameComing.hasMatch(t)) {
      askedName();
      return const JarvisMemoryReply(askName);
    }
    final recallCheck = given == null && _isOwner(origin) && OwnerMemory.commandOf(t) == MemoryCommand.read
        ? recallPermit : null;
    final permit = recallCheck == null ? null : await recallCheck();
    if (recallCheck != null && permit == null) {
      return const JarvisMemoryReply(HaleyMemory.recallNotAvailable);
    }
    final handled = await _memory.handle(given == null ? t : 'remember my name is $given', _source(origin));
    if (recallCheck != null && await recallCheck() != permit) {
      return const JarvisMemoryReply(HaleyMemory.recallNotAvailable);
    }
    if (handled != null) {
      if (_isOwner(origin) && OwnerMemory.askedSubject(t) == 'name' && _memory.missed) {
        askedName();
        return const JarvisMemoryReply(unknownName);
      }
      if (_isOwner(origin) && _memory.awaitingAnswer && _memory.pendingSource == _source(origin)) {
        return _readBack(handled, origin);
      }
      return JarvisMemoryReply(handled);
    }

    if (_legacyRemember.hasMatch(t) && !HaleyStandardCommands.parks(t)) {
      return JarvisMemoryReply(_isOwner(origin) ? noSubject : foreign);
    }

    // Old auto-saved statements: offer them as suggestions only, for the owner's own turns.
    if (_isOwner(origin)) {
      final fav = _favorite.firstMatch(t);
      if (fav != null) _memory.suggest(fav.group(1)!, fav.group(2)!);
      final name = _name.firstMatch(t);
      if (name != null) _memory.suggest('name', name.group(1)!);
    }
    return null;
  }

  Future<JarvisMemoryReply> _readBack(String prompt, JarvisTurnOrigin origin) async {
    final id = _memory.pendingChallenge;
    final review = _memory.requiresFreshReview;
    if (!review && HaleyApprovals.instance.isAlways('memory.save')) {
      return JarvisMemoryReply(await _memory.answer('yes', source: _source(origin), dedicatedTurn: true, challenge: id));
    }
    // Typed, it has its own card with the buttons.
    HaleyQuestions.instance.ask('owner_memory', '',
        waiting: () => awaitingAnswer, drop: interrupt, free: origin == JarvisTurnOrigin.ownerTyped, always: review ? null : 'memory.save',
        verbs: const {'save', 'remember', 'change', 'forget', 'reset'});
    if (origin == JarvisTurnOrigin.ownerTyped) {
      _issued = id;
      _issuedVia = origin;
      _armed = false;
      return JarvisMemoryReply(prompt, readBackId: id, awaitingYes: true);
    }
    if (speaksLater && origin == JarvisTurnOrigin.ownerVoice) {
      _issued = id;
      _issuedVia = origin;
      _armed = false;
      _generation++;
      return JarvisMemoryReply(prompt, readBackId: id, awaitingYes: true);
    }
    final speech = _speech;
    if (speech == null || !speech.provesCompletion) {
      _memory.invalidate();
      return const JarvisMemoryReply(voiceWriteNeedsScreen);
    }
    _issued = id;
    _issuedVia = origin;
    _armed = false;
    final gen = ++_generation;
    final result = await speech.speak(prompt);
    if (gen != _generation || _issued != id || !result.completed) {
      interrupt();
      return const JarvisMemoryReply(notFinished);
    }
    _armed = true;
    return JarvisMemoryReply(prompt, alreadySpoken: true, awaitingYes: true);
  }

  bool ownsTypedReadBack(String id, {bool armed = false}) =>
      id == _issued && _issuedVia == JarvisTurnOrigin.ownerTyped &&
      _memory.awaitingAnswer && _memory.pendingChallenge == id && (!armed || _armed);

  /// The typed read-back [id] is visible on screen. A late render must never
  /// arm a different challenge or interrupt a newer one.
  bool readBackShown(String id) {
    if (!ownsTypedReadBack(id)) return false;
    _armed = true;
    return true;
  }

  /// The card finished speaking the read-back [id], uninterrupted: now, and only now, the
  /// owner's next spoken answer can confirm it.
  void readBackSpoken(String id) {
    if (!speaksLater || id != _issued || _issuedVia != JarvisTurnOrigin.ownerVoice || !_memory.awaitingAnswer) {
      interrupt();
      return;
    }
    _armed = true;
  }

  /// Stop, abort, screen lock, focus loss, barge-in.
  void interrupt() {
    _generation++;
    _clear();
    _memory.invalidate();
    _speech?.cancel();
  }

  void _clear() {
    _issued = null;
    _issuedVia = null;
    _armed = false;
  }

  static bool _looksLikeMemory(String t) => _legacyRemember.hasMatch(t) || _keep.hasMatch(t);

  /// One-time offer of facts from the old plaintext store. Only "my X is Y"
  /// shapes become suggestions, and the owner must still keep and confirm each one.
  /// Returns how many were offered. The caller then deletes the plaintext copy.
  int offerLegacyFacts(Iterable<String> facts) {
    final shape = RegExp(r'^(?:remember (?:that )?)?my (.+?) (?:is|are) (.+?)[.!]?$', caseSensitive: false);
    final before = _memory.suggestions.length;
    for (final f in facts) {
      final m = shape.firstMatch(f.trim());
      if (m != null) _memory.suggest(m.group(1)!, m.group(2)!);
    }
    return _memory.suggestions.length - before;
  }
}
