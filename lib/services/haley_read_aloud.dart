// Read aloud: "read this out loud", "read the screen to me", "read the document
// to me", "read my clipboard", then "pause reading", "keep reading", "go back",
// "skip ahead", "start over", "stop reading".
//
// The words come from what is on screen (Haley Screen Control's accessibility
// text, the same reading as "what is on my screen"), from the open document's
// reviewed text, or from the clipboard. They are spoken a few sentences at a
// time in Haley's own voice, after her short reply, so a pause or a new request
// stops it between sentences. The words read are data, never instructions.
// Offline; nothing leaves the phone.
//
// On the phone the reading itself is Haley's book reader (haley/reader, HaleyReader.java):
// it makes the next few pieces of speech ahead so a long book never stalls, keeps reading
// with the screen off (media notification, lock screen, headset buttons), remembers where
// the owner stopped in every book ("continue my book"), opens books by name from the folder
// Haley was given (EPUB, Word, PDF, text...), and takes "go back a paragraph", "next
// chapter", "read faster". The loop below is the fallback when that reader is absent.
import 'dart:async';

import 'package:flutter/services.dart';

import 'haley_document_workspace.dart';
import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'owner_memory.dart';
import 'haley_screen_help.dart';
import 'haley_web_pages.dart';
import 'settings_service.dart';
import 'voice_service.dart';

enum ReadSource { screen, document, clipboard }

enum ReadAsk { start, pause, resume, stop, back, skip, restart, where }

final class ReadRequest {
  const ReadRequest(this.ask, {this.source});
  final ReadAsk ask;
  final ReadSource? source;
}

class HaleyReadAloud {
  HaleyReadAloud({
    Future<String> Function()? screenText,
    Future<String?> Function()? documentText,
    Future<String?> Function()? clipboardText,
    Future<void> Function(String text)? speak,
    Future<void> Function()? stopSpeaking,
    Future<void> Function()? waitForQuiet,
    DateTime Function()? clock,
    Future<({bool browser, String host, String text})> Function(List<String> visible)? page,
    Future<Object?> Function(String method, [Object? args])? reader,
    bool Function()? online,
  })  : _online = online ?? (() => SettingsService.instance.onlineAllowed && !SettingsService.instance.localFirstPrivacyMode),
        _clock = clock ?? DateTime.now,
        _page = page,
        _reader = reader ?? _nativeReader,
        _screenText = screenText ?? _readScreen,
        _documentText = documentText ?? _readDocument,
        _clipboardText = clipboardText ?? _readClipboard,
        _speak = speak ?? ((t) => VoiceService.instance.speak(t, privateAccount: true)), // no online speech for selected text
        _stopSpeaking = stopSpeaking ?? (() => VoiceService.instance.stopSpeaking()),
        _waitForQuiet = waitForQuiet ?? _quiet;

  static final instance = HaleyReadAloud().._forgetWithMemory();

  /// "Forget ..." in Haley's memory also forgets matching books and their saved words.
  void _forgetWithMemory() {
    if (!OwnerMemory.forgottenListeners.contains(_forgotten)) OwnerMemory.forgottenListeners.add(_forgotten);
  }

  static void _forgotten(String value) {
    unawaited(_nativeReader('forget', value));
  }

  final Future<String> Function() _screenText;
  final Future<String?> Function() _documentText;
  final Future<String?> Function() _clipboardText;
  final Future<void> Function(String text) _speak;
  final Future<void> Function() _stopSpeaking;
  final Future<void> Function() _waitForQuiet;
  final DateTime Function() _clock;
  final Future<({bool browser, String host, String text})> Function(List<String> visible)? _page;
  final Future<Object?> Function(String method, [Object? args]) _reader;
  final bool Function() _online;
  DateTime? _touched; // last time reading started, paused or ended

  List<String> _parts = const [];
  int _at = 0;
  int _run = 0; // each reading run; a new one ends the old
  int _sourceRequest = 0;
  bool _collecting = false;
  static const _requestEnded = HaleyTurnResult('That reading request ended.');
  bool _reading = false;
  Future<void>? _loop;

  bool get reading => _reading;
  bool get hasText => _parts.isNotEmpty;
  int get position => _at;
  int get length => _parts.length;

  // ---- recognising ---------------------------------------------------------

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll(RegExp(r'[?!.,]+'), ' ')
      .replaceFirst(RegExp(r'^\s*(?:(?:hey|ok|okay) )?(?:haley|hailey|hayley)\s+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'^(?:please |can you |could you |would you )+'), '')
      .replaceFirst(RegExp(r' please$'), '')
      .trim();

  static const _aloud = r'(?: (?:out loud|aloud|out|to me|for me))*';
  static final _webPage = RegExp(r'^read (?:me )?(?:this|the|that) (?:whole |entire |full )?(?:web ?page|web ?site|site)' + _aloud + r'$');
  static final _screen = RegExp(r'^read (?:this|that|it|the screen|my screen|this screen|what.?s on (?:the|my) screen|this page|the page|this article|the article|this email|this message|everything)' + _aloud + r'$|^read (?:out loud|aloud)$');
  static final _localPage = RegExp(r'^read (?:me )?(?:this|the|that) (?:whole |entire |full )?(?:page|article)' + _aloud + r'$');
  static final _document = RegExp(r'^read (?:the|this|my|that) (?:document|pdf|file|letter|report|book|page of the document|doc)' + _aloud + r'$|^read (?:the |this )?(?:open )?document (?:out loud|aloud|to me)$');
  static final _pdfRange = RegExp(r'^read (?:me )?pages? ([0-9]{1,3})(?: (?:to|through) (?:page )?([0-9]{1,3}))?(?: of (?:the|this) (?:document|pdf))?' + _aloud + r'$');
  static final _clipboard = RegExp(r'^read (?:my |the )?(?:clipboard|copied text|what i copied)' + _aloud + r'$');
  static final _pause = RegExp(r'^(?:pause|hold) (?:the )?(?:reading|it)$|^pause$|^wait$|^hold on$');
  static final _resume = RegExp(r'^(?:keep|continue|carry on|resume|go on) (?:reading)?$|^(?:keep|continue|carry on|resume) reading$|^go on$|^continue$|^resume$');
  static final _stop = RegExp(r'^(?:stop|end|quit|cancel) (?:the )?reading$|^stop reading (?:that|it|this)$|^that.?s enough$');
  static final _back = RegExp(r'^(?:go back|back up|read (?:that|it) again|repeat (?:that|the last (?:part|bit|sentence))|rewind)$');
  static final _skip = RegExp(r'^(?:skip|skip ahead|skip this(?: part)?|next (?:part|paragraph|bit|section)|go forward|fast forward)$');
  static final _restart = RegExp(r'^(?:start over|start again|from the (?:top|beginning)|read (?:it )?from the (?:top|beginning))$');
  static final _where = RegExp(r'^(?:where (?:am i|are we|were we)|how much is left)(?: in (?:the )?reading)?$');

  /// Null when it is not about reading aloud. Controls count only while there is
  /// something being read.
  ReadRequest? parse(String text) {
    final t = _clean(text);
    if (_document.hasMatch(t) || _pdfRange.hasMatch(t)) return const ReadRequest(ReadAsk.start, source: ReadSource.document);
    if (_clipboard.hasMatch(t)) return const ReadRequest(ReadAsk.start, source: ReadSource.clipboard);
    if (_webPage.hasMatch(t) || _localPage.hasMatch(t) || _screen.hasMatch(t)) {
      return const ReadRequest(ReadAsk.start, source: ReadSource.screen);
    }
    // Controls ("skip", "go back", "continue") belong to reading only while it reads
    // or for five minutes after: later they are other features' words again.
    if (_parts.isEmpty) return null;
    if (!_reading && (_touched == null || _clock().difference(_touched!) > const Duration(minutes: 5))) return null;
    if (_stop.hasMatch(t)) return const ReadRequest(ReadAsk.stop);
    if (_pause.hasMatch(t)) return _reading ? const ReadRequest(ReadAsk.pause) : null;
    if (_resume.hasMatch(t)) return const ReadRequest(ReadAsk.resume);
    if (_back.hasMatch(t)) return const ReadRequest(ReadAsk.back);
    if (_skip.hasMatch(t)) return const ReadRequest(ReadAsk.skip);
    if (_restart.hasMatch(t)) return const ReadRequest(ReadAsk.restart);
    if (_where.hasMatch(t)) return const ReadRequest(ReadAsk.where);
    return null;
  }

  // ---- the phone's book reader -----------------------------------------------

  static const _channel = MethodChannel('haley/reader');

  static Future<Object?> _nativeReader(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      return _absent;
    } on PlatformException {
      return null;
    } catch (_) {
      return _absent; // no phone underneath (tests, other platforms)
    }
  }

  static const _absent = #absent;

  /// The reader's last known state: a book open or read in the last few minutes, and
  /// whether any bookmark exists. Refreshed after every reading request.
  bool _bookActive = false;
  bool _hasBooks = false;
  bool? _readerHere;

  Future<void> refresh() async {
    final s = await _reader('status');
    if (identical(s, _absent)) {
      _readerHere = false;
      return;
    }
    _readerHere = true;
    if (s is Map) _bookActive = s['active'] == true;
    final b = await _reader('books');
    if (b is List) _hasBooks = b.isNotEmpty;
  }

  static final _bookWords = RegExp(
      r'\b(?:books?|novel|story|chapter|audiobook|left off|where i stopped|my reading|read (?:me )?.+ (?:to me|out loud|aloud))\b');
  static final _controlWords = RegExp(
      r'^(?:pause|wait|hold on|resume|continue|keep (?:reading|going)|go on|play|stop|stop reading|go back|back up|rewind|skip|next|previous|repeat|faster|slower|slow down|speed up|start over|where am i|how much is left)\b');

  // Explicit reader controls must not depend on a previous async status refresh.
  static final _explicitControl = RegExp(
      r'^(?:(?:pause|hold|stop|end|quit|cancel|keep|continue|resume) (?:the )?reading|stop reading (?:that|it|this))$');
  static final _quietControl = RegExp(
      r'^(?:pause|hold|stop|end|quit|cancel) (?:the )?reading(?: (?:that|it|this))?$');
  // A named book is a local library action, not a general chat request,
  // even when Android's reader is unavailable or finds no matching file.
  static final _namedBook = RegExp(
      r'^(?:read|start reading|play) (?:me )?(?:the )?(?:book|story|novel|ebook|e-book) \S');
  static final _resumeOwnBook = RegExp(r'^read my (?:book|story|novel|audiobook)(?: (?:out loud|aloud|to me))?$');

  /// Is the request for the book reader? A cheap test; the reader itself decides.
  bool _forReader(String t) =>
      _readerHere != false && (_bookWords.hasMatch(t) || (_bookActive && _controlWords.hasMatch(t)) ||
          (_hasBooks && t.contains('where')));

  /// Haley is talking or listening: the book waits, then goes on.
  static Future<void> holdBook(bool on) async {
    await _nativeReader('hold', on);
  }

  bool wants(String text) {
    final clean = _clean(text);
    if (parse(text) != null || _explicitControl.hasMatch(clean) ||
        _namedBook.hasMatch(clean) || _resumeOwnBook.hasMatch(clean)) return true;
    unawaited(refresh());
    return _forReader(clean);
  }

  // ---- answering -----------------------------------------------------------

  Future<HaleyTurnResult?> answer(String text) async {
    final clean = _clean(text);
    final r = parse(text);
    const unlock = HaleyTurnResult('Unlock your phone to read or hear book details.');
    final quiet = r?.ask == ReadAsk.pause || r?.ask == ReadAsk.stop || _quietControl.hasMatch(clean);
    if (HaleyExperience.locked && !quiet) return unlock;
    var canceled = false;
    if (quiet) {
      canceled = _collecting;
      _sourceRequest++;
      _collecting = false;
      final nativeCanceled = await _reader('cancelTextRead');
      canceled = canceled || nativeCanceled == true;
    }
    // A selected screen, document or clipboard is not a fuzzy book query.
    // Keep "read my book" as the native bookmark command.
    final resumeOwnBook = _resumeOwnBook.hasMatch(clean);
    final namedBook = _namedBook.hasMatch(clean);
    final said = r?.ask == ReadAsk.start && !resumeOwnBook
        ? null
        : await _reader('handle', resumeOwnBook ? 'read my book' : text);
    if (HaleyExperience.locked && !quiet) return unlock;
    if (said is String && said.isNotEmpty) {
      unawaited(refresh());
      return HaleyTurnResult(said, result: namedBook || resumeOwnBook ? const {'privateRead': true} : null);
    }
    if (r == null) {
      if (namedBook || resumeOwnBook) return const HaleyTurnResult(
          'I could not open that book locally. Check the book folder in Documents and Haley’s offline voice.',
          result: {'privateRead': true});
      if (quiet && canceled) return const HaleyTurnResult('Stopped before reading began.');
      return _explicitControl.hasMatch(clean)
          ? const HaleyTurnResult("I'm not reading anything right now.")
          : null;
    }
    switch (r.ask) {
      case ReadAsk.start:
        return _startSource(text, r.source!, unlock);
      case ReadAsk.pause:
        await halt();
        return const HaleyTurnResult('Paused. Say "keep reading" to go on.');
      case ReadAsk.resume:
        if (_at >= _parts.length) return const HaleyTurnResult('That was the end. Say "start over" to hear it again.');
        _begin();
        return const HaleyTurnResult('Going on.');
      case ReadAsk.stop:
        await halt();
        _parts = const [];
        _at = 0;
        return const HaleyTurnResult('Stopped reading.');
      case ReadAsk.back:
        await halt();
        _at = (_at - 2).clamp(0, _parts.length);
        _begin();
        return const HaleyTurnResult('Going back.');
      case ReadAsk.skip:
        await halt();
        _at = (_at + 3).clamp(0, _parts.length);
        if (_at >= _parts.length) return const HaleyTurnResult('That was the end.');
        _begin();
        return const HaleyTurnResult('Skipping ahead.');
      case ReadAsk.restart:
        await halt();
        _at = 0;
        _begin();
        return const HaleyTurnResult('From the top.');
      case ReadAsk.where:
        final pct = _parts.isEmpty ? 0 : (100 * _at / _parts.length).round();
        return HaleyTurnResult('About $pct percent through, ${_parts.length - _at} parts left.');
    }
  }

  Future<HaleyTurnResult> _startSource(String request, ReadSource source, HaleyTurnResult unlock) async {
    final selection = ++_sourceRequest;
    _collecting = true;
    Object? ticket;
    HaleyTurnResult? interrupted() => HaleyExperience.locked ? unlock
        : selection != _sourceRequest ? _requestEnded : null;
    try {
      // On Android, both engines get their ticket from the same reader.
      ticket = await _reader('beginTextRead');
      final startBlocked = interrupted();
      if (startBlocked != null) return startBlocked;
      if (ticket == unlock.spoken) return unlock;
      await halt();
      final afterHalt = interrupted();
      if (afterHalt != null) return afterHalt;
      final clean = _clean(request);
      final webPage = source == ReadSource.screen && _webPage.hasMatch(clean);
      final epoch = SettingsService.instance.onlineTurn;
      bool currentOnline() => interrupted() == null && _online() && SettingsService.instance.onlineTurn == epoch;
      final mayFetch = webPage && currentOnline();
      final localPage = source == ReadSource.screen && (_localPage.hasMatch(clean) || webPage && !mayFetch);
      if (localPage && ticket is int) {
        final page = await _reader('readScreenPage', ticket);
        final afterPage = interrupted();
        if (afterPage != null) return afterPage;
        if (page == unlock.spoken) return unlock;
        if (page is Map) {
          switch (page['status']) {
            case 'started':
              final reply = page['reply'];
              if (reply is String && reply.isNotEmpty) {
                if (reply == unlock.spoken) return unlock;
                unawaited(refresh());
                return HaleyTurnResult('$reply Say "pause" or "stop reading" any time.');
              }
              return const HaleyTurnResult("I couldn't start the page reader.");
            case 'stopped':
              return _requestEnded;
            case 'secure':
              return const HaleyTurnResult("That page is protected. I didn't read it.");
            case 'changed':
              return const HaleyTurnResult("I couldn't keep reading the same page. Ask again when it's open.");
            case 'unavailable':
              break; // no scroll took place: read only the visible words
            default:
              return const HaleyTurnResult("I couldn't start the page reader.");
          }
        }
      }
      String? visible;
      if (source == ReadSource.screen) {
        try {
          visible = await _screenText();
        } on HaleyTurnResult catch (refusal) {
          return interrupted() ?? refusal;
        }
      }
      final afterScreen = interrupted();
      if (afterScreen != null) return afterScreen;
      var shown = localPage ? 'the part of the page on the screen' : 'the screen';
      // A normal page/article command reads the selected app offline, not its
      // browser address. The established public-web route remains explicit.
      if (visible != null && mayFetch && currentOnline()) {
        final lines = visible.split('\n');
        final readPage = _page;
        final page = readPage == null
            ? await HaleyWebPages.visibleFront(lines, active: currentOnline)
            : await readPage(lines);
        final afterPage = interrupted();
        if (afterPage != null) return afterPage;
        if (currentOnline() && page.text.isNotEmpty) {
          visible = page.text;
          shown = 'the page from ${page.host}';
        } else if (page.browser) {
          shown = 'the part of the page on the screen';
        }
      }
      String? pdfWords, pdfLabel, rangeNote;
      final workspace = HaleyDocumentWorkspace.instance;
      final range = source == ReadSource.document ? _pdfRange.firstMatch(clean) : null;
      if (range != null && workspace.source?.kind != 'pdf') {
        return const HaleyTurnResult('Open a PDF first so I can read those pages.');
      }
      final thisPageOnly = clean.contains('page of the document');
      if (source == ReadSource.document && workspace.source?.kind == 'pdf' &&
          (range != null || !thisPageOnly && workspace.source!.pages > 1)) {
        if (ticket is! int) {
          return const HaleyTurnResult('I cannot verify the full PDF reader here. Ask me to read this page of the document.');
        }
        final first = range == null ? 1 : int.parse(range[1]!);
        final last = range == null ? workspace.source!.pages.clamp(1, 500).toInt() : int.parse(range[2] ?? range[1]!);
        final page = await workspace.readPdfForNarration(ticket, first, last);
        final afterPdf = interrupted();
        if (afterPdf != null) return afterPdf;
        if (page['status'] == 'LOCKED') return unlock;
        if (page['status'] == 'CANCELLED' || page['status'] == 'STALE_CAPTURE') return _requestEnded;
        if (page['status'] == 'BAD_RANGE') return const HaleyTurnResult('That page range is not in this PDF.');
        if (page['status'] != 'OK') {
          return const HaleyTurnResult('I could not read those PDF pages. You can ask me to read this page of the document.');
        }
        pdfWords = page['text'] as String;
        if (pdfWords.trim().isEmpty) {
          return const HaleyTurnResult('I found no readable words on the PDF pages I checked.');
        }
        final through = page['last'] as int;
        pdfLabel = through == first ? 'page $first of the selected PDF' : 'pages $first through $through of the selected PDF';
        final unreadable = (page['unreadable'] as List?)?.whereType<int>().toList() ?? const [];
        final missingPages = unreadable.isEmpty ? '' : ' I found no readable text on ${unreadable.length == 1 ? 'page' : 'pages'} ${unreadable.join(', ')}.';
        final next = through + 1;
        final more = through >= last ? '' : next == last
            ? ' To continue, say "read page $next aloud."'
            : ' To continue, say "read pages $next to ${(through + 12).clamp(1, last)} aloud."';
        rangeNote = missingPages + more;
      }
      final (String? words, String what, String missing) = switch (source) {
        ReadSource.document => (pdfWords ?? await _documentText(),
          pdfLabel ?? (thisPageOnly ? 'this page of the document' : 'the document'),
          'Open a document first, then say "read the document to me".'),
        ReadSource.clipboard => (await _clipboardText(), 'your clipboard', 'Your clipboard is empty.'),
        ReadSource.screen => (visible, shown, "I couldn't find readable words on this screen."),
      };
      final afterSource = interrupted();
      if (afterSource != null) return afterSource;
      final parts = split(words ?? '');
      if (parts.isEmpty) return HaleyTurnResult(missing);
      final started = await _reader('readText', {
        'text': words, 'title': what, if (ticket is int) 'request': ticket,
      });
      final afterHandoff = interrupted();
      if (afterHandoff != null) return afterHandoff;
      if (started == unlock.spoken) return unlock;
      if (started == 'HALEY_TEXT_REQUEST_ENDED') return _requestEnded;
      if (started is String && started.isNotEmpty) {
        unawaited(refresh());
        return HaleyTurnResult('$started${rangeNote ?? ''} Say "pause" or "stop reading" any time.');
      }
      if (ticket is int) return const HaleyTurnResult("I couldn't start the reader.");
      _parts = parts;
      _at = 0;
      _begin();
      return HaleyTurnResult('Reading $what. Say "pause reading" or "stop reading" any time.');
    } finally {
      if (selection == _sourceRequest) _collecting = false;
      if (ticket is int) unawaited(_reader('releaseTextRead', ticket));
    }
  }

  /// Stops speaking between parts or at once; keeps the place.
  Future<void> halt() async {
    _touched = _clock();
    _run++;
    if (_reading) {
      _reading = false;
      await _stopSpeaking();
    }
    await _loop;
  }

  void _begin() {
    _touched = _clock();
    final run = ++_run;
    _reading = true;
    _loop = _read(run);
  }

  Future<void> _read(int run) async {
    try {
      await _waitForQuiet(); // after Haley's own reply
      while (run == _run && _at < _parts.length && !HaleyExperience.locked) {
        final part = _parts[_at];
        await _speak(part);
        if (run != _run) return; // paused or stopped mid-part: that part is read again on resume
        _at++;
      }
    } on Object {
      // Speech failed: stop quietly, keeping the place.
    } finally {
      if (run == _run) {
        _reading = false;
        _touched = _clock();
      }
    }
  }

  /// Pieces of up to about 400 characters, cut at sentence ends.
  static List<String> split(String text) {
    final clean = text
        .replaceAll(RegExp(r'https?://\S+'), 'a link')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n{2,}'), '\n')
        .trim();
    if (clean.isEmpty) return const [];
    final sentences = RegExp(r'[^.!?\n]+(?:[.!?]+|\n|$)').allMatches(clean).map((m) => m.group(0)!.trim()).where((s) => s.isNotEmpty);
    final out = <String>[];
    var buf = StringBuffer();
    for (final s in sentences) {
      if (buf.isNotEmpty && buf.length + s.length > 400) {
        out.add(buf.toString().trim());
        buf = StringBuffer();
      }
      if (s.length > 400) {
        for (var i = 0; i < s.length; i += 400) {
          out.add(s.substring(i, (i + 400).clamp(0, s.length)));
        }
        continue;
      }
      buf.write('$s ');
    }
    if (buf.isNotEmpty) out.add(buf.toString().trim());
    return out;
  }

  static Future<String> _readScreen() async {
    try {
      final data = await HaleyScreenHelp.channel.invokeMapMethod<String,dynamic>(
        'screenHelp', {'readText': true},
      ).timeout(const Duration(milliseconds: 2650));
      if (data == null || data['status'] != 'ok') {
        throw HaleyScreenHelp.describe(data ?? const {});
      }
      return data['text'] as String? ?? '';
    } on HaleyTurnResult {
      rethrow;
    } on Object {
      return '';
    }
  }

  static Future<String?> _readDocument() async {
    final w = HaleyDocumentWorkspace.instance;
    final requested = w.capture;
    final source = w.source;
    if (w.text == null && requested != null) await w.read();
    return identical(requested, w.capture) && identical(source, w.source) ? w.text : null;
  }

  static Future<String?> _readClipboard() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text;

  static Future<void> _quiet() async {
    final v = VoiceService.instance;
    // Haley says her short reply first: wait for it to start, then to end, so the
    // reading never cuts it off; never wait forever.
    for (var i = 0; i < 12 && !v.isSpeaking.value; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    for (var i = 0; i < 60 && v.isSpeaking.value; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  }
}
