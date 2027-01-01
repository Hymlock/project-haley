// The skill router (owner's go, Dec 10): when no instant rule takes a request, a model picks
// the ONE skill it asks for from a short list drawn from the skill book, and says the request
// in that skill's own wording, keeping the owner's details. The routes then run it. This takes
// the place of the old "say it again in the matched skill's words" step, which asked the model
// to imitate a single skill chosen by cue words and so could not recover from a wrong match.
//
// Proof (router2.py, 44 loosely worded requests): Gemma 39, Nemotron 38; the right skill was in
// the short list 42 times. The short list always includes the skills for what is on screen.
// Anything that sends, deletes or spends is asked about first ("Did you mean ...? Say yes.").
import 'device_semantic_scorer.dart';
import 'haley_app_control.dart' show AppPage;
import 'haley_ops.dart';
import 'haley_skill_book.dart';

class RouterPick {
  const RouterPick(this.skill, this.request);

  /// The skill chosen; null for "just answer in words".
  final HaleySkill? skill;

  /// The request in the skill's wording, with the owner's details.
  final String request;
}

class HaleySkillRouter {
  static const system =
      'You route requests for Haley, a phone assistant. Pick the ONE skill that does what the owner wants. '
      'Pick "chat" only when the owner wants an answer, an idea or a conversation and no skill fits. '
      'A request that names a thing the owner has (an app, an account, their photos, files, contacts) is a skill, not chat. '
      'A "photo" is one the owner took and lives in the phone\'s gallery. "Show", "find", "see" and "open" never mean make a new picture. '
      'Changing a picture that already exists is an edit, not a new picture. Use what is ON SCREEN to understand "this", "that", "it", "next". '
      'Reply with two lines only: SKILL: the id, then REQUEST: the owner\'s request said the way that skill is asked, '
      'keeping the owner\'s own details (names, things, numbers, times, colours).';

  static const _syn = {
    'photos': 'photo', 'pictures': 'photo', 'picture': 'photo', 'pics': 'photo', 'pic': 'photo', 'image': 'photo', 'images': 'photo',
    'snaps': 'photo', 'selfie': 'photo', 'gallery': 'photo', 'shot': 'photo', 'camera': 'photo',
    'wi': 'wifi', 'fi': 'wifi', 'message': 'text', 'messages': 'text', 'write': 'text', 'wrote': 'text',
    'number': 'contact', 'contacts': 'contact', 'loud': 'volume', 'louder': 'volume', 'quieter': 'volume',
    'jot': 'note', 'notes': 'note', 'wake': 'alarm', 'lights': 'light', 'playlist': 'music', 'song': 'music',
    'songs': 'music', 'directions': 'navigate', 'nearest': 'navigate', 'remember': 'memory', 'friday': 'calendar',
    'tomorrow': 'calendar', 'email': 'mail', 'emails': 'mail', 'clock': 'timer', 'minutes': 'timer',
  };
  static const _stop = {
    'a', 'an', 'the', 'my', 'me', 'i', 'to', 'of', 'for', 'it', 'is', 'in', 'on', 'and', 'please', 'can', 'you', 'could', 'show',
    'tell', 'give', 'what', 'whats', 'how', 'do', 'this', 'that', 'get', 'any', 'here', 'with', 'as',
  };

  static List<String> _toks(String t) => [
        for (final m in RegExp(r'[a-z0-9]+').allMatches(t.toLowerCase().replaceAll("'", '')))
          if (!_stop.contains(m[0]))
            (() {
              final w = _syn[m[0]!] ?? m[0]!;
              return w.endsWith('s') && w.length > 3 ? w.substring(0, w.length - 1) : w;
            })(),
      ];

  static final Map<String, ({Set<String> cue, Set<String> title})> _index = {};

  /// The skills a request could mean: by shared words with each skill's cues, example requests
  /// and title, plus every built skill whose id starts with one of [onScreen] (what is open).
  static List<HaleySkill> shortlist(String said, {Iterable<String> onScreen = const [], int n = 12}) {
    final ws = _toks(said).toSet();
    final scored = <(double, HaleySkill)>[];
    final shown = <HaleySkill>[];
    for (final s in HaleySkillBook.all) {
      if (!_listed(s)) continue;
      if (onScreen.any((p) => s.id == p || s.id.startsWith(p))) {
        shown.add(s);
        continue;
      }
      final ix = _index[s.id] ??= (cue: _toks([...s.cues, ...s.say].join(' ')).toSet(), title: _toks(s.title).toSet());
      var score = 0;
      for (final w in ws) {
        score += (ix.cue.contains(w) ? 2 : 0) + (ix.title.contains(w) ? 1 : 0);
      }
      if (score > 0) scored.add((score / (1 + 0.02 * ix.cue.length), s));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    final out = [...shown.take(6), for (final e in scored.take(n)) e.$2];
    // A page of hers is named: opening it is always one of the choices, whatever else the words
    // resemble ("models page" offered only the list of model files, owner's phone, Dec 12).
    if (AppPage.named(said) != null && !out.any((s) => s.id == 'app.open_page')) {
      out.addAll(HaleySkillBook.all.where((s) => s.id == 'app.open_page'));
    }
    return out;
  }

  /// True when [request] only says the title of [skill] back: it holds nothing the owner said.
  static bool onlyTitle(String request, HaleySkill skill) {
    final r = _toks(request).toSet(), t = _toks(skill.title).toSet();
    return r.isNotEmpty && r.difference(t).length <= r.length ~/ 4;
  }

  /// [shortlist] joined with the skills nearest in meaning, found on the phone by the small model
  /// that searches her memory. Words alone miss "my screen is blinding me"; of 40 loosely put
  /// requests the right skill was listed for 27 by words and 38 by both (PC, the same model file).
  /// With words in common there is no lowest score: a right one can score near nothing, and these
  /// are only candidates.
  /// No such model in this build, or not ready within [wait]: the words alone, as before. The first
  /// time it reads the whole book, so that one may be late; what it read is kept for the next.
  /// [near]: one is clearly near, so the words are probably not plain talk.
  static Future<({List<HaleySkill> of, bool near, bool scored})> candidates(String said, {Iterable<String> onScreen = const [], SemanticBatch? rank, Duration wait = const Duration(milliseconds: 600), int near = 8}) async {
    final byWords = shortlist(said, onScreen: onScreen);
    try {
      final scores = await (rank ?? rankForTest ?? DeviceSemanticScorer.batch)(said, _keys, _lines).timeout(wait);
      if (scores.length != _book.length) return (of: byWords, near: false, scored: false);
      final order = [for (var i = 0; i < _book.length; i++) i]..sort((a, b) => scores[b].compareTo(scores[a]));
      // Plain talk shares no word with any skill and is near none: it goes on to talk at once, and
      // waits for no router. (PC: talk of that kind scored up to 0.35, a request of that kind 0.44.)
      final isNear = scores[order.first] >= talkBelow;
      if (byWords.isEmpty && !isNear) return (of: byWords, near: false, scored: true);
      return (of: {...byWords, for (final i in order.take(near)) _book[i]}.toList(), near: isNear, scored: true);
    } on Object {
      return (of: byWords, near: false, scored: false);
    }
  }

  static const talkBelow = 0.36;

  static SemanticBatch? rankForTest;

  static bool _listed(HaleySkill s) =>
      s.status != SkillStatus.notBuilt && s.say.isNotEmpty && !s.id.startsWith('talk.') && !s.id.startsWith('studio.node.');
  static final List<HaleySkill> _book = [for (final s in HaleySkillBook.all) if (_listed(s)) s];
  static final List<String> _keys = [for (final s in _book) 'skill:${s.id}'];
  static final List<String> _lines = [for (final s in _book) [s.title, ...s.say.take(4)].join('. ')];

  static String prompt(String said, List<HaleySkill> short, {String screen = 'home screen', List<String> apps = const []}) {
    final rows = [
      for (final s in short) '- ${s.id}: ${s.title}. Said like: ${s.say.take(2).join('; ')}',
    ].join('\n');
    return 'ON SCREEN: $screen\n'
        '${apps.isEmpty ? '' : 'INSTALLED APPS: ${apps.take(60).join(', ')}\n'}'
        'SKILLS:\n$rows\n- chat: just answer in words\n'
        'OWNER SAID: "$said"\n'
        'Reply with SKILL: and REQUEST: lines.';
  }

  /// Reads the model's reply. Null when it names no listed skill and no request. A reply with only
  /// a REQUEST line means [fallback] (the cue-matched skill).
  static RouterPick? parse(String reply, List<HaleySkill> short, {HaleySkill? fallback, String? said}) {
    String? id, request;
    for (final line in reply.split('\n')) {
      final l = line.trim();
      final s = RegExp(r'^\W*SKILL:\s*([a-z0-9_.]+)', caseSensitive: false).firstMatch(l);
      if (s != null) id ??= s[1]!.toLowerCase();
      final r = RegExp(r'(?:^|\W)REQUEST:\s*(.+)$', caseSensitive: false).firstMatch(l);
      if (r != null) request ??= r[1]!.replaceAll(RegExp(r'^["“]+|["”]+$'), '').trim();
    }
    if (id == 'chat') return const RouterPick(null, '');
    if (request == null || request.isEmpty || request.length > 300) return null;
    if (id == null) return fallback == null ? null : RouterPick(fallback, request);
    for (final s in short) {
      if (s.id != id) continue;
      // The skill's own title given back is not the request: the owner's words stand.
      String plain(String w) => w.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), ' ').trim();
      final echo = said != null && plain(s.title) == plain(request);
      return RouterPick(s, echo ? said : request);
    }
    return null;
  }

  /// The reworded request would send, delete or spend: asked about first, because the words are the
  /// model's and not the owner's.
  static bool confirmFirst(HaleySkill s, String request) => HaleyOps.effectsOf(s.id, request).any((e) => e.needsYes);
}
