import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'owner_memory.dart';
import 'personality_service.dart';

/// How Haley says things out loud, so she does not sound like a recording (owner, Dec 6:
/// "It just sounds robotic to keep saying the same things over and over again", and "an
/// organic paraphrase run through the speech model so that you don't have to create entries
/// for every single thing").
///
/// Only on the way to the voice; the screen keeps the exact text:
/// * A short line she already said recently is said another way, instantly, from a cache of
///   wordings the phone's own chat model wrote earlier in her personality, while it was loaded
///   and free (never a load, never during a task). Each wording must keep the facts: numbers,
///   names, negations, key words such as "internet", and a yes / no question stays the same
///   question. The cache is refreshed after a week and remade when her personality changes.
///   On a cache miss a light built-in variation is used. First-time lines stay as written.
/// * Everything is said in full (owner, Dec 14: "The default should be verbosity"); links and file
///   paths by their names. With Short answers on (off unless the owner turns it on), long or
///   technical replies (paths, links, lists, code, error text) are spoken as a short
///   summary. "Give me the details", "read the full thing", "what was the file path?" read
///   the full text or the asked part; "keep going" reads on.
///
/// One switch in Settings turns rewording off (on by default), another turns short answers on.
/// The phone's model: an instruction and a line in, the reworded line out (null: none free).
typedef RephraseModel = Future<String?> Function(String instruction, String line);

class HaleyPhrasing {
  HaleyPhrasing._();
  static final HaleyPhrasing instance = HaleyPhrasing._();

  @visibleForTesting
  factory HaleyPhrasing.forTest(
          {Random? random, DateTime Function()? clock, RephraseModel? model, String Function()? persona}) =>
      HaleyPhrasing._()
        .._random = random ?? Random(1)
        .._clock = clock ?? DateTime.now
        .._model = model ?? ((_, _) async => null)
        .._persona = persona ?? (() => 'test|style')
        .._on = true;

  static const _key = 'haley_speech_variety_v1';

  Random _random = Random();
  DateTime Function() _clock = DateTime.now;
  RephraseModel _model = _phoneModel;

  /// Off under flutter test unless a test turns it on, so other suites keep exact wording.
  bool _on = !_underTest;
  static bool get _underTest {
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  bool get enabled => _on;

  static const _shortKey = 'haley_short_answers';
  bool _short = false;

  /// The owner asked for short spoken answers; the rest on request.
  bool get shortAnswers => _short;
  Future<void> setShortAnswers(bool on) async {
    _short = on;
    await (await SharedPreferences.getInstance()).setBool(_shortKey, on);
  }

  Future<void> init() async {
    if (_underTest) return;
    final p = await SharedPreferences.getInstance();
    _on = p.getBool(_key) ?? true;
    _short = p.getBool(_shortKey) ?? false;
    await _loadCache();
    PersonalityService.instance.addListener(_personaChanged);
    if (!OwnerMemory.forgottenListeners.contains(forgotten)) OwnerMemory.forgottenListeners.add(forgotten);
  }

  Future<void> refresh() async {
    final p = await SharedPreferences.getInstance();
    _on = p.getBool(_key) ?? true;
    _short = p.getBool(_shortKey) ?? false;
  }

  /// Forget means forget: no cached wording or details text may still hold [value].
  void forgotten(String value) {
    final v = value.trim().toLowerCase();
    if (v.length < 3) return;
    bool has(String s) => s.toLowerCase().contains(v);
    _cache.removeWhere((line, e) => has(line) || has('${e['w']}'));
    _todo.removeWhere(has);
    _recent.removeWhere(has);
    _lastSaid.removeWhere((k, w) => has(k) || has(w));
    if (_full != null && has(_full!)) _full = _rest = null;
    unawaited(_saveCache());
  }

  /// A new personality: every cached line is made again, in the new manner.
  void _personaChanged() {
    for (final line in _cache.keys) {
      if (!_todo.contains(line) && _needsFill(line)) _todo.add(line);
    }
    if (_todo.isNotEmpty) {
      _fillTimer?.cancel();
      _fillTimer = Timer(fillDelay, () => unawaited(fill()));
    }
  }

  Future<void> setEnabled(bool on) async {
    _on = on;
    final p = await SharedPreferences.getInstance();
    await p.setBool(_key, on);
  }

  // ---------------------------------------------------------------------------------------
  // Rewording repeated lines

  static const _channel = MethodChannel('com.local.haley/embedded_chat');
  static const _budget = Duration(seconds: 10); // background only; never in front of speech

  static const _instruction =
      'Reword the line Haley is about to say so it sounds natural and not repeated. Keep the exact '
      'meaning and every fact, number and name. Keep it as short, first person, plain spoken English. '
      'If it asks a question, it must still be the same yes-or-no question. Reply with only the new line.';

  /// The phone's chat model, only when it is already loaded and idle (native side decides).
  static Future<String?> _phoneModel(String instruction, String line) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      return await _channel.invokeMethod<String>('rephrase', [
        {'role': 'system', 'content': instruction},
        {'role': 'user', 'content': line},
      ]).timeout(_budget, onTimeout: () {
        unawaited(_channel.invokeMethod('cancelRephrase').catchError((_) => null));
        return null;
      });
    } catch (_) {
      return null; // missing, busy, locked: plain line
    }
  }

  /// Lines said recently, so only repeats are reworded.
  final List<String> _recent = [];
  final Map<String, String> _lastSaid = {};

  static final _negation = RegExp(r"\b(?:not|no|never|nothing|none|cannot|can't|won't|don't|didn't|isn't|without|off)\b",
      caseSensitive: false);
  static final _keyWord = RegExp(
      r'\b(?:internet|online|offline|wifi|wi-fi|locked|unlock|memory|saved|deleted|cancelled|stopped|ready|minutes?|seconds?|hours?)\b',
      caseSensitive: false);

  /// The model's wording, if it keeps everything that matters; null otherwise.
  @visibleForTesting
  static String? keeps(String original, String? reworded) {
    if (reworded == null) return null;
    var r = reworded.trim().replaceAll(RegExp(r'^["“]+|["”]+$'), '').trim();
    if (r.isEmpty || r.contains('\n') || r.length > original.length * 1.6 + 20) return null;
    // A blank left to fill in ("head [direction] for about [distance]") is not a wording.
    if (RegExp(r'[\[\]{}<>]').hasMatch(r) && !RegExp(r'[\[\]{}<>]').hasMatch(original)) return null;
    if (r.toLowerCase() == original.toLowerCase()) return null;
    final o = original.trim();
    final asks = o.endsWith('?');
    if (asks != r.endsWith('?') || '?'.allMatches(r).length != '?'.allMatches(o).length) return null;
    bool has(RegExp re, String s) => re.hasMatch(s);
    if (has(_negation, o) != has(_negation, r)) return null;
    final lower = r.toLowerCase();
    for (final m in RegExp(r'\d+(?:[.:]\d+)?').allMatches(o)) {
      if (!r.contains(m.group(0)!)) return null;
    }
    for (final m in _keyWord.allMatches(o)) {
      final w = m.group(0)!.toLowerCase().replaceFirst(RegExp(r's$'), '');
      if (!lower.contains(w)) return null;
    }
    // Names and quoted words (capitalised inside the sentence, or in quotes) stay.
    for (final m in RegExp(r'(?<=[a-z,] )[A-Z][\w-]+|"[^"]+"').allMatches(o)) {
      if (!r.contains(m.group(0)!)) return null;
    }
    return r;
  }

  /// Light built-in variety when no model is free: a few common openers and acknowledgements.
  static final List<(RegExp, List<String>)> _light = [
    (RegExp(r'^(?:One moment(?: please)?|Just a second|Give me a moment)\.$'), ['One moment.', 'Just a second.', 'Give me a moment.']),
    (RegExp(r'^(?:On it(?: now)?|Working on that now)\.$'), ['On it.', 'Doing that now.', 'Right away.']),
    (RegExp(r'^(?:Done|All done)\.$'), ['Done.', 'All done.', 'That is done.']),
    (RegExp(r'^(?:Saved|Got it, saved)\.$'), ['Saved.', 'Got it, saved.', 'Saved that.']),
    (RegExp(r'^I could not (.+)$'), [r'I could not $1', r'I was not able to $1', r'Sorry, I could not $1']),
    (RegExp(r'^(?:Okay|Alright|Sure), (.+)$'), [r'Okay, $1', r'Alright, $1', r'Sure, $1']),
  ];

  final Map<String, int> _last = {};

  String _pick(String key, List<String> options, [Match? m, String? not]) {
    final last = _last[key];
    String fill(String o) {
      var out = o;
      if (m != null) {
        for (var g = m.groupCount; g >= 1; g--) {
          out = out.replaceAll('\$$g', m.group(g) ?? '');
        }
      }
      return out;
    }

    var choices = [for (var i = 0; i < options.length; i++) if (i != last && fill(options[i]) != not) i];
    if (choices.isEmpty) choices = [for (var i = 0; i < options.length; i++) if (i != last) i];
    final i = choices[_random.nextInt(choices.length)];
    _last[key] = i;
    var out = options[i];
    if (m != null) {
      for (var g = m.groupCount; g >= 1; g--) {
        out = out.replaceAll('\$$g', m.group(g) ?? '');
      }
    }
    return out;
  }

  /// A dot ends a sentence only before a space or the end: "example.com" and "3.5" stay whole.
  static final _sentence = RegExp(r'\S.*?(?:[.!?]+(?:\s+|$)|$)', dotAll: true);

  /// Light variation of [text], sentence by sentence. Questions and quotes stay as they are.
  String vary(String text) {
    final out = StringBuffer();
    for (final m in _sentence.allMatches(text)) {
      final raw = m.group(0)!;
      final s = raw.trim();
      out
        ..write(_varySentence(s))
        ..write(raw.substring(raw.trimRight().length));
    }
    return out.toString();
  }

  String _varySentence(String s) {
    if (s.isEmpty || s.endsWith('?') || s.contains('"')) return s;
    for (final (re, options) in _light) {
      final m = re.firstMatch(s);
      if (m != null) return _pick(re.pattern, options, m, s);
    }
    return s;
  }

  // Cache: wordings made ahead of time, so speaking never waits on the model (owner, Dec 6:
  // "user experience caching should always be provided, just like any professional app").
  // Only generic lines are kept (no digits, names or quotes), so no personal fact is stored.

  static const _cacheKey = 'haley_phrasing_cache_v1';
  static const _perLine = 4;
  static const _stale = Duration(days: 7);

  /// line -> {'w': [wordings], 'at': ms made, 'p': personality key}
  Map<String, Map<String, Object?>> _cache = {};
  final List<String> _todo = [];
  bool _filling = false;
  Timer? _fillTimer;
  String Function() _persona = _personaNow;

  static String _personaNow() {
    final p = PersonalityService.instance;
    return '${p.archetype.name}|${p.humor.name}|${p.formality.name}|${p.buildVoicePersona()}';
  }

  static final _privateBits = RegExp(r'\d|"|(?<=[a-z,] )[A-Z]');

  /// Generic enough to keep in the cache.
  static bool cacheable(String line) =>
      line.length <= 200 && !line.contains('\n') && !_privateBits.hasMatch(line);

  Future<void> _loadCache() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_cacheKey);
    if (raw == null) return;
    try {
      _cache = {
        for (final e in (jsonDecode(raw) as Map).entries)
          '${e.key}': Map<String, Object?>.from(e.value as Map),
      };
    } catch (_) {
      _cache = {};
    }
  }

  Future<void> _saveCache() async {
    if (_cache.length > 150) {
      final oldest = _cache.entries.toList()
        ..sort((a, b) => ((a.value['at'] as num?) ?? 0).compareTo((b.value['at'] as num?) ?? 0));
      for (final e in oldest.take(_cache.length - 150)) {
        _cache.remove(e.key);
      }
    }
    final p = await SharedPreferences.getInstance();
    await p.setString(_cacheKey, jsonEncode(_cache));
  }

  /// The cached wordings for [line] that still fit the current personality.
  List<String> cached(String line) {
    final e = _cache[line];
    if (e == null || e['p'] != _persona()) return const [];
    return [for (final w in (e['w'] as List? ?? const [])) '$w'];
  }

  bool _needsFill(String line) {
    final e = _cache[line];
    if (e == null || e['p'] != _persona()) return true;
    final at = DateTime.fromMillisecondsSinceEpoch((e['at'] as num?)?.toInt() ?? 0);
    return _clock().difference(at) > _stale || cached(line).length < 2;
  }

  void _queue(String line) {
    if (!cacheable(line) || !_needsFill(line) || _todo.contains(line)) return;
    _todo.add(line);
    if (_todo.length > 20) _todo.removeAt(0);
    _fillTimer?.cancel();
    _fillTimer = Timer(fillDelay, () => unawaited(fill()));
  }

  /// Quiet time after speaking before the model is used for the cache.
  @visibleForTesting
  Duration fillDelay = const Duration(seconds: 20);

  /// Makes wordings for queued lines while the phone's model is loaded and free. Stops at the
  /// first refusal (busy, not loaded, locked); the queue waits for the next quiet moment.
  Future<void> fill() async {
    if (_filling || !_on) return;
    _filling = true;
    try {
      var changed = false;
      while (_todo.isNotEmpty) {
        final line = _todo.first;
        final persona = _persona();
        final style = persona.split('|').last;
        final got = <String>[];
        final written = <String>{};
        var refused = false;
        for (var i = 0; i < _perLine + 2 && got.length < _perLine; i++) {
          final avoid = got.isEmpty ? '' : '\n(Not like these: ${got.join(' / ')})';
          final r = await _model('$_instruction Haley\'s manner: $style', '$line$avoid');
          if (r == null) {
            refused = true;
            break;
          }
          // The same wording again: asking once more only keeps the graphics chip busy
          // (phone, Dec 11: four identical answers in a row while a text was being sent).
          if (!written.add(r.trim())) break;
          final ok = keeps(line, r);
          if (ok != null && !got.contains(ok)) got.add(ok);
        }
        if (got.isNotEmpty) {
          _cache[line] = {'w': got, 'at': _clock().millisecondsSinceEpoch, 'p': persona};
          changed = true;
        }
        if (refused) break;
        _todo.removeAt(0);
      }
      if (changed) await _saveCache();
    } finally {
      _filling = false;
    }
  }

  /// A repeated short line, said another way at once: a cached wording, else a light
  /// variation. The first time a line is said it stays as written. Never waits on the model.
  String reword(String text) {
    final line = text.trim();
    if (line.isEmpty || line.length > 200 || line.contains('\n')) return text;
    final seen = _recent.contains(line);
    _recent
      ..remove(line)
      ..add(line);
    if (_recent.length > 60) _recent.removeAt(0);
    _queue(line);
    if (!seen) return text;
    final previous = _lastSaid[line];
    final options = [line, ...cached(line)].where((w) => w != previous).toList();
    final out = options.length > 1 ? options[_random.nextInt(options.length)] : vary(line);
    _lastSaid[line] = out;
    return out;
  }

  // ---------------------------------------------------------------------------------------
  // Short spoken summary of long or technical replies

  static final _url = RegExp(r'https?://[^\s)>\]]*[^\s)>\].,!?;:]');
  static final _path = RegExp(r'(?:[A-Za-z]:\\|/(?:storage|sdcard|data|home|Users|mnt)/|content://)[^\s,;)]+'
      r'|(?:[\w.-]+/){2,}[\w.-]+\.\w{1,5}');
  static final _fence = RegExp(r'```[\s\S]*?(?:```|$)');
  static final _listLine = RegExp(r'^\s*(?:[-*•]|\d+[.)])\s+(.*)$');
  static final _errorLine = RegExp(r'(?:Exception|Error|error:|stack trace|^\s+at [\w.$]+\()', multiLine: true);

  /// Long or technical: worth a spoken summary.
  static bool isTechnical(String text) {
    final t = text.trim();
    if (t.length > 500) return true;
    if (t.contains('```') || _url.hasMatch(t) || _path.hasMatch(t)) return true;
    final lists = t.split('\n').where((l) => _listLine.hasMatch(l)).length;
    if (lists >= 4) return true;
    return '\n'.allMatches(t).length >= 2 && _errorLine.hasMatch(t);
  }

  static String _short0(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    return host.isEmpty ? 'a link' : 'a link on ${host.replaceFirst(RegExp(r'^www\.'), '')}';
  }

  static String _fileName(String path) {
    final name = path.split(RegExp(r'[\\/]')).lastWhere((p) => p.isNotEmpty, orElse: () => '');
    final bare = name.replaceFirst(RegExp(r'\.\w{1,5}$'), '').replaceAll(RegExp(r'[_-]+'), ' ').trim();
    return bare.isEmpty ? 'the file' : bare;
  }

  /// All of [text], with links and file paths said by their names.
  static String aloud(String text) => text
      .replaceAllMapped(_url, (m) => _short0(m.group(0)!))
      .replaceAllMapped(_path, (m) => _fileName(m.group(0)!));

  /// One or two spoken sentences for a long or technical [text].
  String summarize(String text, {bool onScreen = true}) {
    var t = text.replaceAll('\r\n', '\n');
    final hadCode = _fence.hasMatch(t);
    t = t.replaceAll(_fence, ' ');
    final items = <String>[];
    final prose = <String>[];
    for (final line in t.split('\n')) {
      final l = _listLine.firstMatch(line);
      if (l != null) {
        items.add(l.group(1)!.trim());
      } else if (line.trim().isNotEmpty && !_errorLine.hasMatch(line)) {
        prose.add(line.trim());
      }
    }
    String plain(String s) => s
        .replaceAllMapped(_url, (m) => _short0(m.group(0)!))
        .replaceAllMapped(_path, (m) => _fileName(m.group(0)!))
        .replaceAll(RegExp(r'[*_`#>]+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final body = plain(prose.join(' '));
    final said = StringBuffer();
    for (final m in _sentence.allMatches(body)) {
      final s = m.group(0)!.trim();
      if (said.isNotEmpty && said.length + s.length > 200) break;
      said.write('${said.isEmpty ? '' : ' '}$s');
      if (said.length > 120) break;
    }
    var out = said.toString().trim();
    if (out.endsWith(':')) out = '${out.substring(0, out.length - 1)}.';
    if (out.isNotEmpty && !RegExp(r'[.!?]$').hasMatch(out)) out = '$out.';
    if (items.length >= 2) {
      final first = plain(items.first);
      out = '$out There are ${items.length} of them'
          '${first.isNotEmpty && first.length <= 60 ? ', starting with ${first.replaceAll(RegExp(r'[.!?:]+$'), '')}' : ''}.';
    } else if (items.length == 1 && out.length < 120) {
      out = '$out ${plain(items.first)}';
    }
    if (out.trim().isEmpty) out = hadCode ? 'Here is the code.' : 'Here is what I found.';
    final dropped = out.length + 20 < text.length || hadCode || _url.hasMatch(text) || _path.hasMatch(text);
    if (!dropped) return out.trim();
    final tail = onScreen
        ? _pick('tail.screen', const [
            'The full details are on screen.',
            'The rest is on screen, or ask me for the details.',
            'Ask me if you want the details.',
          ])
        : _pick('tail.ask', const ['Ask me if you want the details.', 'Say "give me the details" for the rest.']);
    return '${out.trim()} $tail';
  }

  // ---------------------------------------------------------------------------------------
  // The way to the voice, and "give me the details"

  String? _full;
  DateTime? _fullAt;
  String? _rest;
  String? _passThrough;

  /// What the voice says for [text]: a summary for long or technical text (the full text
  /// stays on screen), another wording for a repeated line, else [text]. Never waits.
  Future<String> forSpeech(String text) async => _speech(text, onScreen: true);

  /// The same for the wake panel's headless answers, which show only what is said.
  String forPanel(String text) => _speech(text, onScreen: false);

  String _speech(String text, {required bool onScreen}) {
    if (text.isEmpty || text == _passThrough || !_on && !_short) return text;
    final String out;
    if (isTechnical(text)) {
      _full = text;
      _fullAt = _clock();
      _rest = null;
      out = _short ? summarize(text, onScreen: onScreen) : aloud(text);
    } else if (!_on) {
      out = text;
    } else {
      out = reword(text);
    }
    _passThrough = out;
    return out;
  }

  /// The phone's model is about to do real work: stop any rewording and wait a while
  /// before filling the cache again.
  void modelBusy() {
    if (_filling) unawaited(_channel.invokeMethod('cancelRephrase').catchError((_) => null));
    if (_todo.isNotEmpty) {
      _fillTimer?.cancel();
      _fillTimer = Timer(fillDelay, () => unawaited(fill()));
    }
  }

  /// Text already prepared for the voice (for example after cleaning) passes on unchanged.
  void prepared(String text) => _passThrough = text;

  static const _chunk = 450;

  static final _detailsAsk = RegExp(
      r"^(?:(?:hey |ok |okay )?haley[, ]+)?(?:please )?(?:(?:can you |could you )?(?:read|say|tell|give|show)(?: me)?(?: out)?(?: the| all)? ?"
      r"(?:full thing|whole thing|full text|whole text|full answer|whole answer|full reply|rest|details|full details|whole of it|all of it|everything|specifics)"
      r"|what (?:was|is|were|are) (?:the |that )?(?:file |full )?(?:path|paths|link|links|url|address|error|code|list|items|file name|filename)"
      r"|more details|the details|details please|full details)(?: please)?[.!?]*$",
      caseSensitive: false);
  static final _more = RegExp(r"^(?:keep going|go on|continue|read more|more|and then)[.!?]*$", caseSensitive: false);

  /// A request for the details of the last summary, while it is still fresh (10 minutes).
  bool wantsDetails(String said) {
    final t = said.trim();
    if (_rest != null && _more.hasMatch(t)) return true;
    final at = _fullAt;
    return _full != null && at != null && _clock().difference(at) < const Duration(minutes: 10) && _detailsAsk.hasMatch(t);
  }

  // These commands explicitly refer to a prior reply, unlike generic "keep going"
  // or a standalone question about a path. Do not send them to the model when absent.
  static final _panelDetails = RegExp(
      r"^(?:(?:hey |ok |okay )?haley[, ]+)?(?:please )?(?:(?:can you |could you )?(?:read|say|tell|give|show)(?: me)?(?: out)?(?: the| all)? ?"
      r"(?:details|full details|full answer|whole answer|full reply|full thing|whole thing|full text|whole text)|more details|the details|details please|full details)(?: please)?[.!?]*$",
      caseSensitive: false);

  bool wantsPanelDetails(String said) =>
      wantsDetails(said) || _panelDetails.hasMatch(said.trim());

  Future<String?> panelDetails(String said) async {
    if (!wantsPanelDetails(said)) return null;
    return await details(said) ?? 'I do not have a recent reply with more details to read.';
  }

  /// The full text or the asked part, read in pieces ("keep going" for more).
  Future<String?> details(String said) async {
    if (!wantsDetails(said)) return null;
    final t = said.trim().toLowerCase();
    if (_more.hasMatch(t)) return _say(_rest!);
    final full = _full!;
    String? part;
    if (RegExp(r'\b(?:path|paths|file ?name)\b').hasMatch(t)) {
      final paths = _path.allMatches(full).map((m) => m.group(0)!).toSet().toList();
      part = paths.isEmpty ? 'There was no file path in it.' : paths.join('. ');
    } else if (RegExp(r'\b(?:link|links|url|address)\b').hasMatch(t)) {
      final urls = _url.allMatches(full).map((m) => m.group(0)!).toSet().toList();
      part = urls.isEmpty ? 'There was no link in it.' : urls.join('. ');
    } else if (RegExp(r'\berror\b').hasMatch(t)) {
      final lines = full.split('\n').where((l) => _errorLine.hasMatch(l)).take(3).map((l) => l.trim()).toList();
      part = lines.isEmpty ? 'There was no error text in it.' : lines.join('. ');
    } else if (RegExp(r'\bcode\b').hasMatch(t)) {
      final code = _fence.allMatches(full).map((m) => m.group(0)!.replaceAll('```', '').trim()).join('\n');
      part = code.isEmpty ? 'There was no code in it.' : code;
    } else if (RegExp(r'\b(?:list|items)\b').hasMatch(t)) {
      final items = full.split('\n').map((l) => _listLine.firstMatch(l)?.group(1)).whereType<String>().toList();
      part = items.isEmpty ? 'There was no list in it.' : items.join('. ');
    }
    return _say(part ?? full);
  }

  String _say(String text) {
    var piece = text;
    _rest = null;
    if (_short && text.length > _chunk) {
      var cut = text.lastIndexOf(RegExp(r'[.!?\n]\s'), _chunk);
      if (cut < 200) cut = text.lastIndexOf(' ', _chunk);
      if (cut < 1) cut = _chunk;
      piece = '${text.substring(0, cut + 1).trim()} Say "keep going" for more.';
      _rest = text.substring(cut + 1).trim();
    }
    _passThrough = piece;
    return piece;
  }

  @visibleForTesting
  void resetForTest() {
    _last.clear();
    _recent.clear();
    _lastSaid.clear();
    _full = _fullAt = _rest = _passThrough = null;
  }
}
