import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'haley_calendar.dart';
import 'haley_document_workspace.dart';
import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_media_studio_engine.dart';
import 'haley_name_match.dart';
import 'haley_pictures.dart';
import 'haley_read_aloud.dart';
import 'haley_shared_files.dart';
import 'haley_skill_book.dart';
import 'haley_translation.dart';
import 'notes_knowledge_service.dart';

/// Something the owner just gave her: a file shared or picked, a photo or a video taken for her.
/// It stays in the share inbox; this is only which one "this" is, for ten minutes.
///
/// What it says is data. It is read out, copied or kept when the owner asks, and never taken for a
/// request.
class HaleyCapture {
  HaleyCapture(this.file, {this.text, DateTime? now}) : _now = now;

  final DateTime? _now;

  final SharedFile file;

  /// Its words, read on the phone; null when it has none or they could not be read.
  final String? text;

  late final ({String said, DateTime start, bool allDay})? date = text == null ? null : HaleyCaptures.dateIn(text!, now: _now);

  /// What was found in it. They order the buttons and are part of what a pick is remembered for.
  late final Set<String> traits = {if (text != null) 'words', if (date != null) 'date'};

  bool fits(String accepts) {
    final [kind, ...trait] = accepts.split(':');
    return kind == file.kind.name && trait.every(traits.contains);
  }

  /// "a picture with a date", "a PDF": what a pick is remembered for.
  String get sort => '${RegExp('^[aeiou]').hasMatch(file.kindWord) ? 'an' : 'a'} ${file.kindWord}'
      '${date != null ? ' with a date' : file.kind == SharedKind.picture && text != null ? ' with words' : ''}';
}

/// What she was given, and where it goes (one-turn design, step E). The same on her
/// screen and on the card: with words, "this" is the thing given; without, she asks once what to do
/// with it and remembers the pick for that kind.
class HaleyCaptures {
  HaleyCaptures({HaleySharedFiles? files, HaleyDocumentWorkspace? workspace, DateTime Function()? clock,
    Future<HaleyTurnResult?> Function(String said)? readAloud,
    HaleyCalendar? calendar,
    Future<String> Function(Uint8List bytes, String name)? describe,
    Future<String> Function(String text, String to)? translate})
      : _files = files ?? HaleySharedFiles.instance,
        _ws = workspace,
        _clock = clock ?? DateTime.now,
        _readAloud = readAloud ?? HaleyReadAloud.instance.answer,
        _calendar = calendar,
        _describe = describe ?? _look,
        _translate = translate ?? ((text, to) => HaleyTranslation().translateText(text, 'en', to));

  static final instance = HaleyCaptures();

  /// The card sends this, with how many, when something was added and nothing was said.
  static const mark = '\u0001given ';

  final HaleySharedFiles _files;
  final HaleyDocumentWorkspace? _ws;
  final DateTime Function() _clock;
  final Future<HaleyTurnResult?> Function(String said) _readAloud;
  final HaleyCalendar? _calendar;
  final Future<String> Function(Uint8List bytes, String name) _describe;
  final Future<String> Function(String text, String to) _translate;
  HaleyDocumentWorkspace get _docs => _ws ?? HaleyDocumentWorkspace.instance;

  HaleyCapture? _front;
  DateTime? _until, _itUntil;
  bool _brought = false;

  /// Counts up whenever what was given is dropped or replaced.
  int _turn = 0;
  static const _gone = 'That is not there any more, so I did nothing.';

  /// The one thing given last, while "this" still means it.
  HaleyCapture? get front => _until != null && _clock().isBefore(_until!) ? _front : null;

  /// The card closed, the phone locked, or something else was given.
  void drop() {
    _turn++;
    _front = null;
    _until = _itUntil = null;
    _brought = false;
  }

  final _offered = <String>{};

  /// Her own screen came to the front with something shared a moment ago: the same question. Null
  /// when nothing new was. What the card was given is asked about on the card.
  Future<HaleyTurnResult?> arrived() async {
    final fresh = [
      for (final f in await _files.list())
        if (_clock().difference(f.at).inSeconds.abs() < 60 && f.from != 'Haley panel' && !_offered.contains(f.id)) f,
    ];
    if (fresh.isEmpty) return null;
    _offered.addAll([for (final f in fresh) f.id]);
    return given(fresh.length);
  }

  /// [count] things were just added. One: what should she do with it? Several: which one first?
  Future<HaleyTurnResult> given(int count) async {
    drop();
    final turn = _turn;
    final all = await _files.listChecked();
    if (turn != _turn) return const HaleyTurnResult(_gone);
    if (all == null) return const HaleyTurnResult('I could not check what you gave me. Unlock the phone and try again.');
    final files = all.take(count < 1 ? 1 : count).toList();
    if (files.isEmpty) return const HaleyTurnResult('That is not there any more. Give it to me again.');
    if (files.length == 1) return _first(files.single);
    if (files.length > 6) {
      return HaleyTurnResult('${HaleySharedFiles.summary(files)} Open Shared with Haley to choose one.');
    }
    final names = HaleyNameMatch.unique([for (final f in files) f.name]);
    HaleyNameMatch.instance.ask('given_which', 'these', names,
        // An answer to this question alone: after a drop or a newer share its files are not taken up again.
        (pick) async => turn == _turn ? (await _first(files[names.indexOf(pick)])).spoken : _gone, keep: false);
    return HaleyTurnResult('I have ${files.length} files. Say or tap the one to start with: ${names.join(', ')}.');
  }

  Future<HaleyTurnResult> _first(SharedFile file) async {
    final c = await _take(file);
    return c == null ? const HaleyTurnResult(_gone) : _ask(c);
  }

  /// Null when it was dropped, or something else given, while it was being read.
  Future<HaleyCapture?> _take(SharedFile file) async {
    final turn = ++_turn;
    final text = await _words(file);
    if (turn != _turn) return null;
    final c = HaleyCapture(file, text: text, now: _clock());
    _front = c;
    _brought = false;
    _until = _clock().add(const Duration(minutes: 10));
    _itUntil = _clock().add(const Duration(minutes: 2));
    return c;
  }

  /// Read without keeping it open: what is open in the reader stays the owner's. With a document
  /// open already, that one is left alone and this one counts as having no words yet.
  Future<String?> _words(SharedFile file) async {
    if (!file.readable || _docs.source != null || _docs.busy) return null;
    Object? mine;
    try {
      final got = await _files.extractText(file, onOpened: (source) => mine = source);
      return got.text;
    } on Object {
      return null;
    } finally {
      // Only what was opened here: the owner may have opened another document meanwhile.
      if (mine != null && identical(_docs.source, mine)) await _docs.close();
    }
  }

  // ---- no words: what should I do with it ----------------------------------

  /// The skills that take [c], the ones for what was found in it first.
  static List<HaleySkill> offers(HaleyCapture c) {
    final fit = [
      for (final s in HaleySkillBook.all)
        if (s.offer.isNotEmpty && s.accepts.any(c.fits)) s,
    ];
    bool found(HaleySkill s) => s.accepts.any((a) => a.endsWith(':date') && c.fits(a));
    return [...fit.where(found), ...fit.where((s) => !found(s))];
  }

  /// The code behind each button, by skill id. A test holds it against the skill book.
  late final Map<String, Future<String> Function(HaleyCapture c)> does = {
    'plan.calendar': _toCalendar,
    'media.describe': _lookAt,
    'media.read_aloud': _read,
    'talk.translate': _askLanguage,
    'phone.clipboard': _copy,
    'plan.notes': _toNotes,
    'media.viewer': _show,
    'studio.play': _play,
  };

  Future<HaleyTurnResult> _ask(HaleyCapture c) async {
    final offered = offers(c);
    if (offered.isEmpty) {
      return HaleyTurnResult('I have ${c.file.name}. I cannot open a ${c.file.kindWord} yet, so I keep it for a week in Shared with Haley.');
    }
    final by = {for (final s in offered.take(6)) s.offer: s};
    final names = HaleyNameMatch.instance;
    final said = await names.choose('given', c.sort, by.keys.toList(), (pick) => _do(c, by[pick]!.id));
    // Asked, not yet answered.
    if (names.waitingKind != 'given') return _private(said);
    return HaleyTurnResult('What should I do with this ${c.file.kindWord}?');
  }

  Future<String> _do(HaleyCapture c, String skill) async {
    // Removed, replaced or locked away since: nothing is done with another one.
    // Looked at again after the check: it may have been dropped while the inbox answered.
    if (!identical(front, c) || !((await _files.listChecked())?.any((f) => f.id == c.file.id) ?? false) || !identical(front, c)) {
      return 'I could not do that: ${c.file.name} is not there any more.';
    }
    _itUntil = _clock().add(const Duration(minutes: 2));
    // Its own words, said back: kept out of the history (read by the card and by her screen).
    HaleyNameMatch.instance.did(const {'privateRead': true});
    return does[skill]!(c);
  }

  // ---- with words: "this" is what was given ----------------------------------

  static const _it = r'(?:this|that|it|these words|the (?:words|text)(?: (?:in|on|of) (?:this|that|it))?|(?:this|that|the) (?:picture|photo|image|screenshot|pdf|document|file|text|page|letter|flyer|receipt|video|recording|audio)(?: i (?:just )?(?:gave|sent|took|added|shared)(?: you| with you)?)?)';
  static final _orders = <(RegExp, String)>[
    (RegExp('^(?:put|add|save) $_it (?:to|on|in|into) (?:my |the )?calendar\$'), 'plan.calendar'),
    (RegExp('^(?:put|add|save|keep) $_it (?:to|on|in|into|as) (?:a |my |the )?notes?\$'), 'plan.notes'),
    (RegExp('^copy $_it(?: to (?:my |the )?clipboard)?\$'), 'phone.clipboard'),
    (RegExp('^(?:read|read out) $_it(?: (?:out loud|aloud|out|to me))*\$|^what does $_it say\$'), 'media.read_aloud'),
    (RegExp("^(?:what(?:s| is) (?:in |on )?$_it|describe $_it|look at $_it|tell me (?:what(?:s| is) (?:in|on)|about) $_it)\$"), 'media.describe'),
    (RegExp('^(?:show|open)(?: me)? $_it\$'), 'media.viewer'),
    (RegExp('^(?:play|open) $_it\$'), 'studio.play'),
  ];
  static final _toLanguage = RegExp('^translate $_it (?:to|into|in) ([a-z]+)\$');
  static final _about = RegExp('\\b(?:this|that|it)\\b|\\b(?:the|my) (?:picture|photo|image|screenshot|pdf|document|file|video|recording)\\b');

  static final _named = RegExp('\\bthis\\b|\\b(?:that|the|my) (?:picture|photo|image|screenshot|pdf|document|file|video|recording)\\b');
  /// What another skill does to the thing given: only then is it put in front for that one.
  static final _handed = RegExp('^(?:send|share|print|cast|crop|rotate|resize|edit|enhance|sharpen|trim|cut|summarize|summarise|sum up|explain|translate|transcribe|sign|fill)\\b.*\\b(?:this|that|it|picture|photo|image|screenshot|pdf|document|file|video|recording)\\b');

  static String _plain(String said) => said.toLowerCase().replaceAll(RegExp(r"[’'?!.,]"), '')
      .replaceFirst(RegExp(r'^(?:hey )?haley '), '').replaceFirst(RegExp(r'^(?:please |can you |could you |would you )+'), '')
      .replaceFirst(RegExp(r' please$'), '').replaceAll(RegExp(r'\s+'), ' ').trim();

  static final _fileSize = RegExp(
      r'^(?:how (?:big|large) is (?:this|that|the selected) file|'
      r'(?:whats|what is) the size of (?:this|that|the selected) file)$');

  static bool wantsFileSize(String said) => _fileSize.hasMatch(_plain(said));

  Future<HaleyTurnResult> fileSize({bool Function()? stillActive}) async {
    bool active() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!active()) return _private('Unlock your phone to check the file size.');
    if (_docs.source != null || _docs.busy) {
      return _private((await _docs.readOriginalPdfSize(stillActive: active)).spoken);
    }
    final selected = front;
    if (selected == null) {
      return _private('Share the file with Haley and select it first, then ask its size.');
    }
    final version = _turn;
    int? size;
    try {
      size = await _files.sizeOf(selected.file);
    } on Exception {
      // No longer available or no verified size. Never read the file to guess.
    }
    if (!active() || version != _turn || !identical(selected, front) || _docs.source != null || _docs.busy) {
      return _private('That file is no longer selected. Nothing was opened.');
    }
    return size == null ? _private('I could not verify the size of that file.')
        : _private('${selected.file.name} is ${selected.file.sizeWords}.');
  }

  bool wants(String said) {
    if (said.startsWith(mark) || wantsFileSize(said)) return true;
    if (front == null) return false;
    final t = _plain(said);
    // "Turn it off", "open that" are soon about something else: those count only right after.
    return _about.hasMatch(t) && (_named.hasMatch(t) || _clock().isBefore(_itUntil!));
  }

  /// Null when the words are for another skill: the thing given is then where that one looks for
  /// "this" (the picture cards, the reader or the studio).
  Future<HaleyTurnResult?> answer(String said) async {
    if (said.startsWith(mark)) return given(int.tryParse(said.substring(mark.length)) ?? 1);
    if (wantsFileSize(said)) return fileSize();
    // "Translate it" may be the button of the question still waiting.
    final picked = HaleyNameMatch.instance.waiting ? await HaleyNameMatch.instance.reply(said) : null;
    if (picked != null) return _private(picked);
    final c = front;
    if (c == null) return null;
    final t = _plain(said);
    final to = _toLanguage.firstMatch(t);
    final language = to == null ? null : HaleyTranslation.languages[to[1]!];
    if (language != null && c.text != null) return _private(await _intoLanguage(c, language));
    for (final (words, skill) in _orders) {
      if (!words.hasMatch(t)) continue;
      final takes = HaleySkillBook.all.firstWhere((s) => s.id == skill).accepts;
      if (takes.any(c.fits)) return _private(await _do(c, skill));
      if (skill == 'plan.calendar') return const HaleyTurnResult('I could not find a date in it. Say the day, like "add dinner to my calendar on Friday".');
    }
    if (_named.hasMatch(t) || _handed.hasMatch(t)) await _bring(c);
    return null;
  }

  /// What was in it stays out of the history and out of what an online model is sent.
  HaleyTurnResult _private(String said) => HaleyTurnResult(said, result: const {'privateRead': true});

  /// Puts it where the other skills look for "this".
  Future<void> _bring(HaleyCapture c) async {
    if (_brought) return;
    _brought = true;
    switch (c.file.kind) {
      case SharedKind.picture:
        await _show(c);
      case SharedKind.pdf || SharedKind.table || SharedKind.text:
        if (_docs.source == null) await _files.openInReader(c.file);
      case SharedKind.audio || SharedKind.video:
        await _inStudio(c);
      case SharedKind.office || SharedKind.other:
        break;
    }
  }

  // ---- what is done with it --------------------------------------------------

  Future<String> _read(HaleyCapture c) async {
    await _files.openInReader(c.file);
    if (_docs.text == null) return 'I could not read any words in ${c.file.name}.';
    return (await _readAloud('read the document to me'))?.spoken ?? _docs.text!;
  }

  Future<String> _copy(HaleyCapture c) async {
    await Clipboard.setData(ClipboardData(text: c.text!));
    return 'Copied the words of ${c.file.name}.';
  }

  Future<String> _toNotes(HaleyCapture c) async {
    await NotesKnowledgeService.instance.addNote(title: c.file.name, content: c.text!, tags: const ['shared']);
    return 'Saved the words of ${c.file.name} in your notes.';
  }

  Future<String> _toCalendar(HaleyCapture c) async {
    final d = c.date!;
    // Its first line that is not the date itself, and only as the event's name.
    final title = c.text!.split('\n').map((l) => l.trim())
        .firstWhere((l) => RegExp('[A-Za-z]{3}').hasMatch(l) && !_day.hasMatch(l), orElse: () => c.file.name);
    return await (_calendar ?? HaleyCalendar.instance).add(
            title: title.length > 60 ? title.substring(0, 60).trim() : title, start: d.start, allDay: d.allDay, said: d.said) ??
        'I could not add it: I need your calendar permission first. It is in Permissions.';
  }

  Future<String> _askLanguage(HaleyCapture c) async {
    final names = [for (final code in const ['es', 'fr', 'de', 'it', 'pt']) ?HaleyTranslation.languageName(code)];
    HaleyNameMatch.instance.ask('given_language', 'this', names,
        (pick) => _intoLanguage(c, HaleyTranslation.languages[pick.toLowerCase()]!), keep: false);
    return 'Into which language?';
  }

  Future<String> _intoLanguage(HaleyCapture c, String to) async {
    if (!identical(front, c)) return _gone;
    final words = c.text!.trim();
    final whole = words.length <= 500;
    final said = await _translate(whole ? words : words.substring(0, words.lastIndexOf(RegExp(r'\s'), 500).clamp(1, 500)), to);
    return whole ? said : '$said That is the beginning of it.';
  }

  Future<String> _lookAt(HaleyCapture c) async {
    final bytes = await _files.bytes(c.file.id);
    if (!identical(front, c)) return _gone;
    return bytes == null ? 'I could not open ${c.file.name}. It may be too large.' : _describe(bytes, c.file.name);
  }

  static Future<String> _look(Uint8List bytes, String name) async {
    final card = haleyPictureBoard.show(bytes, name);
    return await haleyPictureBoard.lookAt(card, 'what is in this picture');
  }

  Future<String> _show(HaleyCapture c) async {
    if (c.file.kind != SharedKind.picture) return _files.openInReader(c.file);
    final bytes = await _files.bytes(c.file.id);
    if (!identical(front, c)) return _gone;
    if (bytes == null) return 'I could not open ${c.file.name}. It may be too large.';
    haleyPictureBoard.show(bytes, c.file.name);
    return 'Here it is.';
  }

  Future<bool> _inStudio(HaleyCapture c) async {
    final path = await _files.mediaPath(c.file);
    return path != null && await haleyStudio.openSharedCopy(id: c.file.id, path: path, title: c.file.name,
        video: c.file.kind == SharedKind.video, active: () => identical(front, c));
  }

  Future<String> _play(HaleyCapture c) async {
    if (!await _inStudio(c)) return 'I could not open ${c.file.name} in the studio.';
    return (await haleyStudio.answer('play it'))?.spoken ?? 'It is open in the studio. Say play.';
  }

  // ---- what was found in it ----------------------------------------------------

  static final _day = RegExp(
      r'\b(?:(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.? \d{1,2}(?:st|nd|rd|th)?\b|\d{1,2}/\d{1,2}(?:/\d{2,4})?\b)',
      caseSensitive: false);
  static final _hour = RegExp(r'\b(1[0-2]|0?[1-9])(?::([0-5]\d))?\s*([ap])\.?m\b', caseSensitive: false);

  /// The first day written in [text] that is still ahead, with the hour written near it.
  static ({String said, DateTime start, bool allDay})? dateIn(String text, {DateTime? now}) {
    final today = now ?? DateTime.now();
    for (final m in _day.allMatches(text)) {
      final year = RegExp(r'^\s*,?\s*(20\d\d)\b|/(\d{2,4})$').firstMatch(m[0]!.contains('/') ? m[0]! : text.substring(m.end));
      final found = HaleyCalendar(now: () => today).range(m[0]!.replaceFirst(RegExp(r'(?<=/\d{1,2})/\d{2,4}$'), ''));
      var day = found.from;
      final y = int.tryParse(year?[1] ?? year?[2] ?? '');
      if (y != null) day = DateTime(y < 100 ? 2000 + y : y, day.month, day.day);
      if (day.isBefore(DateTime(today.year, today.month, today.day))) continue;
      final near = text.substring(m.end, (m.end + 60).clamp(0, text.length));
      final h = _hour.firstMatch(near);
      final hour = h == null ? null : int.parse(h[1]!) % 12 + (h[3]!.toLowerCase() == 'p' ? 12 : 0);
      final start = hour == null ? day : DateTime(day.year, day.month, day.day, hour, int.parse(h![2] ?? '0'));
      return (said: HaleyCalendar.whenSaid(start, hour == null), start: start, allDay: hour == null);
    }
    return null;
  }
}
