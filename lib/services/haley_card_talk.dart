import 'dart:math' as math;
import 'dart:ui' show Rect;

/// The card commands, one set for every kind of card (owner, Dec 11: "Anything we develop for card
/// commands is for all cards"): pictures, files, sounds, songs, recordings, documents, code,
/// charts, details, the queue, and any kind added later. A table of cards goes in with what was
/// said; which cards it means and what happens to them comes out. Nothing here knows how a card is
/// drawn, and nothing goes through the queue: these are done at once.
///
/// It is strict on purpose. Every word has to be part of a card command, so "close picture one and
/// text Mom" is left for the request splitter, and "set an alarm for two and three" is never taken.

enum CardAct { close, open, front, back, bigger, smaller, reset, dock, undock, fold, unfold, duplicate, organize, play, resume, pause, stop }

/// One open card. [kind] is what its title says (picture, sound, document, code, ...).
class CardRef {
  const CardRef(this.key, this.kind, {this.docked = false, this.folded = false, this.layer = false, this.playing = false, this.paused = false, this.copies = true, this.bounds, this.subtype});
  final String key;
  final String kind;
  /// Verified native file subtype, for type-specific organization only.
  final String? subtype;
  final bool docked, folded;
  /// Actual panel footprint, relative to the whole shared card surface.
  final Rect? bounds;

  /// There can be a second one of it. Not of the one live queue, or of a recording being made.
  final bool copies;

  /// Its own player is running, or stopped halfway.
  final bool playing, paused;

  /// On Haley's own picture table, not one of the wake panel's native cards.
  final bool layer;
}

/// What one command does to the cards it names.
class CardJob {
  const CardJob(this.act, this.cards, {this.edge, this.every = false, this.deleted = false});
  final CardAct act;
  final List<CardRef> cards;
  final String? edge;

  /// All the cards were named, and whether "delete" was the word for closing them.
  final bool every, deleted;
}

/// What to do, or only what to say ([jobs] empty).
class CardPlan {
  const CardPlan(this.jobs, {this.say});
  final List<CardJob> jobs;
  final String? say;
}

class CardTalk {
  CardTalk({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;

  static const _layoutOnlyKinds = {'office', 'word', 'excel', 'powerpoint', 'pdf'};

  static const askWhich = 'Which one? Say the first, the second, and so on.';

  ({List<_Clause> clauses, int at, DateTime when, List<CardRef> opened, String? front})? _asked;

  /// Whether "Which one?" still waits for its answer.
  bool get waiting => _asked != null && _now().difference(_asked!.when) < const Duration(seconds: 40);

  void forget() => _asked = null;

  /// Whether [words] are card commands for these cards. Changes nothing.
  bool wants(String words, List<CardRef> opened, String? front) => _plan(words, opened, front, peek: true) != null;

  /// What [words] do to the cards ([opened] in the order they were opened, [front] the key of the
  /// card in front), or null when they are about something else.
  CardPlan? plan(String words, List<CardRef> opened, String? front) => _plan(words, opened, front, peek: false);

  CardPlan? _plan(String words, List<CardRef> opened, String? front, {required bool peek}) {
    final asked = waiting ? _asked : null;
    if (!peek) _asked = null;
    if (opened.isEmpty) return null;
    final t = _plain(words);
    if (t.isEmpty) return null;
    final table = _Table(opened, front);

    if (asked != null) {
      final answer = t.replaceFirst(RegExp(r'^(?:it was|it is|its|i mean|i meant|i said|no) '), '');
      final set = _Set.parse(answer, answering: true);
      if (set != null && !set.ambiguous) {
        final clauses = [...asked.clauses];
        final was = clauses[asked.at];
        clauses[asked.at] = _Clause(was.act, set.orKind(was.set.kind), edge: was.edge, verb: was.verb);
        // "The second" is the second she asked about, whatever has opened or closed since.
        final plan = _resolve(clauses, _Table(asked.opened, asked.front), peek: peek);
        if (plan == null) return null;
        final now = {for (final c in opened) c.key: c};
        if (plan.jobs.any((j) => j.cards.any((c) => !now.containsKey(c.key)))) {
          return const CardPlan([], say: 'That card is not open any more.');
        }
        return CardPlan([
          for (final j in plan.jobs)
            CardJob(j.act, [for (final c in j.cards) now[c.key]!], edge: j.edge, every: j.every, deleted: j.deleted),
        ], say: plan.say);
      }
    }
    final heard = _sound(t, opened, front, peek: peek);
    if (heard != null) return heard;
    final clauses = _plainOrganize.hasMatch(t)
        ? [_Clause(CardAct.organize, _Set.parse('all')!, edge: _layout(t), verb: 'organize')]
        : _clauses(t);
    return clauses == null ? null : _resolve(clauses, table, peek: peek);
  }

  // "Play sound one", "start playing", "play them all", "pause", "stop the second song". The card
  // has its own player, so these are never looked for in a music app (owner's phone, Dec 12: "no
  // sound program offered to play it"). Words that name no open sound card go on to the music.
  static final _play = RegExp(r'^(?:(play|start playing|start|listen to|let me hear|hear)|(resume|continue|unpause|keep playing))(?: (.+?))?(?: again)?$');
  static final _hush = RegExp(r'^(?:(pause)|stop playing|stop|quit playing)(?: (.+?))?$');
  static const _itself = {'it', 'that', 'this', 'that one', 'this one', 'playback', 'the playback'};

  CardPlan? _sound(String t, List<CardRef> opened, String? front, {required bool peek}) {
    const playable = {'sound', 'song', 'audio'};
    final sounds = [for (final c in opened) if (playable.contains(c.kind)) c];
    if (sounds.isEmpty) return null;
    final on = [for (final c in sounds) if (c.playing || c.paused) c];
    final table = _Table(sounds, front);
    CardPlan one(CardAct act, List<CardRef> cards) => CardPlan([CardJob(act, cards)]);
    final hush = _hush.firstMatch(t);
    if (hush != null) {
      // Nothing of hers is playing: it is about the music, or about her talking.
      if (on.isEmpty || t == 'stop') return null;
      final act = hush[1] != null ? CardAct.pause : CardAct.stop;
      final what = hush[2];
      if (what == null || _itself.contains(what)) return one(act, on);
      final set = _Set.parse(what, answering: true);
      if (set == null || set.ambiguous || (set.kind != null && !playable.contains(set.kind))) return null;
      // A bare type (stop the sound/song) means that type's active
      // player, not the front card of that type if it is silent.
      final found = set.bareKind && set.kind != null ? table.of(set.kind) : table.find(set).cards;
      final these = [for (final c in found) if (on.contains(c)) c];
      if (these.isNotEmpty) return one(act, these);
      return found.isEmpty ? null : CardPlan(const [], say: '${_cap(names(found, opened))} ${found.length == 1 ? 'is' : 'are'} not playing.');
    }
    final m = _play.firstMatch(t);
    if (m == null) return null;
    final what = m[3];
    if (what == null || _itself.contains(what)) {
      final paused = [for (final c in on) if (c.paused) c];
      if (paused.isNotEmpty) return one(CardAct.resume, [paused.last]);
      if (m[2] != null || (what == null && const {'start', 'hear', 'let me hear', 'listen to'}.contains(m[1]))) return null;
      return one(CardAct.play, [table._frontOf(null)!]);
    }
    final set = _Set.parse(what, answering: true);
    if (set == null || (set.kind != null && !playable.contains(set.kind))) return null;
    // "Play my last song" is the newest one she made, whatever is open.
    if (!set.saidCard && set.kind != null && (set.last || (set.mine && !set.all))) return null;
    return _resolve([_Clause(CardAct.play, set, verb: 'play')], table, peek: peek);
  }

  CardPlan? _resolve(List<_Clause> clauses, _Table table, {required bool peek}) {
    final jobs = <CardJob>[];
    for (var i = 0; i < clauses.length; i++) {
      final c = clauses[i];
      // Exact file-type aliases are layout/size commands only, never file opening/deletion,
      // unless the card itself is named ("close the Word card", "dock office one"): then every
      // card command works on it, as on every other card (owner, Dec 11-12).
      final typedLayout = const {CardAct.organize, CardAct.bigger, CardAct.smaller, CardAct.reset}.contains(c.act);
      final cardNamed = c.set.saidCard || c.set.items.any((item) => item.number != null);
      if (!typedLayout && !cardNamed &&
          (_layoutOnlyKinds.contains(c.set.kind) ||
              c.set.items.any((item) => _layoutOnlyKinds.contains(item.kind)))) return null;
      final found = c.set.back && jobs.isNotEmpty ? _Found(jobs.last.cards) : table.find(c.set);
      // "Which one?" only when there is more than one it could be.
      if (found.ask) {
        if (_notOurs(c, table.of(c.set.kind))) return null;
        if (!peek) _asked = (clauses: clauses, at: i, when: _now(), opened: table.opened, front: table.front);
        return const CardPlan([], say: askWhich);
      }
      if (found.cards.isEmpty) {
        if ((typedLayout && _layoutOnlyKinds.contains(c.set.kind)) ||
            (c.act == CardAct.organize && const {'picture', 'sound', 'song', 'audio', 'recording'}.contains(c.set.kind))) {
          return CardPlan(const [], say: 'There is no ${c.set.kind} card open.');
        }
        // "Open document two" with one document card open means the file, not a card.
        if (c.act == CardAct.open || c.act == CardAct.duplicate || c.verb == 'delete' || c.verb == 'clear' || found.say == null) return null;
        return CardPlan(const [], say: found.say);
      }
      if (_notOurs(c, found.cards)) return null;
      // One card fills the screen at a time; the others are a swipe or a word away.
      jobs.add(CardJob(c.act, c.act == CardAct.open ? [found.cards.first] : found.cards,
          edge: c.edge, every: c.set.kind == null && c.set.all && !c.set.but, deleted: c.verb == 'delete'));
    }
    return CardPlan(jobs);
  }

  /// Words that fit a card command but mean something else for this kind of card.
  static bool _notOurs(_Clause c, List<CardRef> cards) {
    final set = c.set;
    if (cards.isEmpty) return false;
    final other = cards.any((x) => x.kind != 'picture');
    // "Delete the recording", "copy the document" and "clear the queue" are about the thing itself.
    if (other && !set.saidCard && (c.verb == 'delete' || c.verb == 'clear')) return true;
    // "Duplicate sound two" and "duplicate it" mean the card.
    if (other && !set.saidCard && c.act == CardAct.duplicate && set.kind != null && !set.items.any((i) => i.number != null)) return true;
    // "Restore the document" goes back to an older version of it.
    if (other && set.kind != null && !set.saidCard && (c.verb == 'restore' || c.verb == 'reopen')) return true;
    if (c.act == CardAct.reset && !set.saidCard && cards.every((x) => x.kind == 'queue')) return true;
    // "Open file two" picks from the list on the Files card.
    if (set.kind == 'file' && !set.saidCard) return true;
    if (c.act == CardAct.open && !set.saidCard) {
      // "Show my pictures" and "show my last picture" are the library; "open the second one" may be
      // about a list she just read out, unless picture cards are open.
      if (set.all || set.mine || set.last) return true;
      if (set.kind == null && !cards.any((x) => x.layer)) return true;
      if (set.bareKind && set.kind == 'picture') return true;
    }
    return false;
  }

  // ---- what is said back ------------------------------------------------------------------

  /// One line for everything done. [jobs] are the jobs as they went: the edge a card landed on is
  /// in [CardJob.edge], and [untouched] holds the cards a job had nothing to do for.
  static String tell(List<CardJob> jobs, List<CardRef> opened, {Map<CardJob, List<CardRef>> untouched = const {}}) =>
      [for (final j in jobs) _tell(j, opened, untouched[j] ?? const [])].join(' ');

  static String _edge(String? e) => switch (e) {
        'right' => 'on the right',
        'top' => 'at the top',
        'bottom' => 'at the bottom',
        _ => 'on the left',
      };

  static String _tell(CardJob j, List<CardRef> opened, List<CardRef> untouched) {
    final done = [for (final c in j.cards) if (!untouched.contains(c)) c];
    if (done.isEmpty) {
      final n = names(untouched, opened), be = untouched.length == 1 ? 'is' : 'are';
      return switch (j.act) {
        CardAct.undock => opened.length == untouched.length && untouched.length > 1 ? 'None of them is docked.' : '${_cap(n)} $be not docked.',
        CardAct.unfold => '${_cap(n)} $be already open.',
        CardAct.duplicate => untouched.every((c) => c.kind == 'queue')
            ? 'There is only the one queue.'
            // One live session per document (owner, Dec 27): Full screen shows that same one.
            : untouched.every((c) => c.kind == 'office')
                ? 'A live document has only the one card. Full screen shows the same document.'
                : 'I can copy that once the recording is saved.',
        CardAct.play || CardAct.resume || CardAct.pause || CardAct.stop => '${_cap(n)} ${untouched.length == 1 ? 'has' : 'have'} no sound to play.',
        _ => 'I cannot do that with $n.',
      };
    }
    final every = done.length == opened.length && done.length > 1;
    final n = every ? 'them' : names(done, opened);
    final one = done.length == 1;
    String state(String what) => every ? 'All of them are $what' : '${_cap(n)} ${one ? 'is' : 'are'} $what';
    if (j.deleted) {
      return 'Took ${names(done, opened)} off the table. ${one ? 'It is' : 'They are'} still in your picture library; delete ${one ? 'it' : 'them'} there in Generated images.';
    }
    return switch (j.act) {
      CardAct.close => 'Closed $n.',
      CardAct.open => 'Opening $n.',
      CardAct.front => '${state('in front')}.',
      CardAct.back => '${state('at the back')}.',
      CardAct.bigger => 'Bigger: ${every ? 'all of them' : n}.',
      CardAct.smaller => 'Smaller: ${every ? 'all of them' : n}.',
      CardAct.reset => '${state('back to ${one ? 'its' : 'their'} normal size')}.',
      CardAct.dock => 'Docked $n ${_edge(j.edge)}.',
      CardAct.undock => 'Undocked $n.',
      CardAct.fold => '${state('folded to ${one ? 'its title' : 'their titles'}')}${j.edge == null ? '' : ' ${_edge(j.edge)}'}.',
      CardAct.unfold => '${state('open')}${done.every((c) => c.docked && c.layer) ? ' on ${one ? 'its' : 'their'} dock' : ''}.',
      CardAct.duplicate => 'Copied $n.',
      CardAct.organize => switch (j.edge) {
          'sideBySide' => 'Side by side.',
          'stack' => 'Stacked.',
          'byType' => 'Organized by type.',
          'byTime' => 'Newest first.',
          _ => 'In a grid.',
        },
      CardAct.play => 'Playing ${names(done, opened)}.',
      CardAct.resume => 'Playing.',
      CardAct.pause => 'Paused.',
      CardAct.stop => 'Stopped.',
    };
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static String _list(List<String> parts) =>
      parts.length < 2 ? parts.join() : '${parts.take(parts.length - 1).join(', ')} and ${parts.last}';

  /// "pictures 1 and 2", "picture 1 and sound 2": the numbers the cards' own titles show.
  static String names(List<CardRef> cards, List<CardRef> opened) {
    final kinds = <String, List<int>>{};
    for (final c in cards) {
      final same = [for (final x in opened) if (x.kind == c.kind) x];
      (kinds[c.kind] ??= []).add(same.indexWhere((x) => x.key == c.key) + 1);
    }
    return _list([
      for (final MapEntry(key: kind, value: numbers) in kinds.entries)
        '$kind${numbers.length > 1 ? (_noPlural.contains(kind) ? ' cards' : 's') : ''} ${_list([for (final n in numbers..sort()) '$n'])}',
    ]);
  }

  static const _noPlural = {'audio', 'code', 'details'};

  static const _all = {
    'close', 'hide', 'remove', 'dismiss', 'enlarge', 'shrink', 'open', 'show', 'expand', 'bring', 'move', 'dock', 'undock', 'minimize', 'fold',
    'collapse', 'unfold', 'restore', 'duplicate', 'reset', 'organize', 'arrange', 'sort', 'stack',
  };

  /// The card command [words] most likely were when the first word came out wrong: "organized
  /// pictures", "closing the first two", "or pictures" (only its start was heard). Null when the
  /// first word is fine or could be anything. Used only when the words as heard meant nothing.
  static String? likely(String words) {
    final t = _plain(words), cut = t.indexOf(' ');
    if (cut < 2) return null;
    final first = t.substring(0, cut), rest = t.substring(cut + 1);
    if (_all.contains(first)) return null;
    // "Full screen picture one" with the "full" lost. One numbered, pointed-at or front card only:
    // "screen recording" and "screen time" are something else.
    if (first == 'screen') {
      final card = _Set.parse(rest);
      return card != null && !card.ambiguous && !card.all && rest.contains(' ') ? 'fullscreen $rest' : null;
    }
    for (final v in _all) {
      final stem = v.endsWith('e') ? v.substring(0, v.length - 1) : v;
      if (first == '${stem}ed' || first == '${stem}ing' || first == '${v}s') return '$v $rest';
    }
    // The start of one command only, and nothing after it but cards.
    final named = _Set.parse(rest);
    if (named == null || named.ambiguous) return null;
    final could = [for (final v in _all) if (v.startsWith(first)) v];
    return could.length == 1 ? '${could.single} $rest' : null;
  }

  // ---- the words --------------------------------------------------------------------------

  static String _plain(String words) => words
      .toLowerCase()
      .replaceAll('’', "'")
      .replaceAll("'", '')
      .replaceAll('&', ' and ')
      .replaceAll(RegExp(r'full ?-?screen(?:ed)?'), 'fullscreen')
      .replaceAll('sound review', 'soundreview')
            .replaceAll(RegExp(r'\baudio files?\b'), 'audio cards')
      .replaceAllMapped(RegExp(r'\b(sounds?|songs?) files\b'), (m) => m[1]!.endsWith('s') ? m[1]! : '${m[1]}s')
      .replaceAllMapped(RegExp(r'\b(sound|song) file\b'), (m) => m[1]!)
      // "Close my card" is heard as "cart" (owner's phone, Dec 12). Only with words no shopping cart takes.
      .replaceFirstMapped(RegExp(r'^((?:(?:please|haley|can you|could you|now) )*(?:close|hide|dismiss|minimi[sz]e|enlarge|duplicate|organi[sz]e|arrange|tidy|stack|line up)(?: up)?(?: (?:my|the|this|that|all|of|these|those|last|first|second|third))*) cart(s?)\b'), (m) => '${m[1]} card${m[2]}')
      .replaceAll(RegExp(r'[,;]+'), ' , ')
      .replaceAll(RegExp(r'[^a-z0-9, ]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim()
      .replaceFirst(
          RegExp(r'^(?:(?:hey|okay|ok|haley|now|and|then|please|just|can you|could you|would you|will you|i want you to|i want to|id like to|id like you to|lets|go ahead and|,) )+'), '')
      .replaceFirst(RegExp(r'(?: (?:please|now|for me|thanks|thank you|haley|,))+$'), '')
      .trim();

  static final _plainOrganize = RegExp(
    r'^(?:organi[sz]e|arrange|tidy)(?: (?:up|out))?(?: (?:in a grid|side by side|by type|by time|newest first|in a stack))?$',
  );

  static const _verbs = r'(?:close|hide|remove|delete|dismiss|clear|get rid of|take|put|make|turn|enlarge|shrink|grow|blow up|open|show|expand|fullscreen|pull|bring|move|send|snap|stick|slide|dock|undock|minimi[sz]e|fold|collapse|unfold|unminimi[sz]e|restore|reopen|duplicate|copy|reset|organi[sz]e|arrange|sort|group|tidy|clean up|line up|lay out|straighten|stack|cascade)';
  static final _next = RegExp('(?: ,)?(?: and)?(?: then| also)? (?=$_verbs\\b)');

  static List<_Clause>? _clauses(String t) {
    if (!RegExp('^$_verbs\\b').hasMatch(t)) return null;
    final out = <_Clause>[];
    var from = 0;
    for (final m in [..._next.allMatches(t), null]) {
      // A verb inside a command ("put it in front and ...") only ends it after a joining word.
      if (m != null && !RegExp(r',|\band\b|\bthen\b').hasMatch(m[0]!)) continue;
      final c = _clause(t.substring(from, m?.start ?? t.length).trim());
      if (c == null) return null;
      out.add(c);
      if (m != null) from = m.end;
    }
    return out;
  }

  static _Clause? _clause(String t) {
    for (final (pattern, act, set, edge) in _grammar) {
      final m = pattern.firstMatch(t);
      if (m == null) continue;
      var which = _Set.parse(m[set]!);
      if (act == CardAct.organize && which?.bareKind == true && which?.kind == 'audio') {
        which = _Set(items: const [_One(kind: 'audio', all: true)], kind: 'audio');
      }
      if (which == null) continue;
      String? side;
      for (var g = edge; g > 0 && g <= m.groupCount; g++) {
        side ??= m[g];
      }
      return _Clause(act, which, edge: act == CardAct.organize ? _layout(t) : side, verb: t.split(' ').first);
    }
    return null;
  }

  /// How cards are laid out: a BoardLayout's name.
  static String _layout(String t) {
    if (RegExp(r'\b(?:type|kind)\b').hasMatch(t)) return 'byType';
    if (RegExp(r'\b(?:time|date|newest|latest|recent)\b').hasMatch(t)) return 'byTime';
    if (RegExp(r'\b(?:side by side|row|line|lined)\b').hasMatch(t)) return 'sideBySide';
    if (RegExp(r'\b(?:stack|cascade|pile)\b').hasMatch(t)) return 'stack';
    return 'grid';
  }

  static const _side = r'(left|right|top|bottom)';
  static const _more = r'(?:(?:a (?:little|bit)|a little bit|much|way) )?';

  /// Each way of asking: the words, what it does, where the cards are named, where the edge is.
  static final List<(RegExp, CardAct, int, int)> _grammar = [
    (RegExp(r'^(?:organi[sz]e|arrange|sort|group|tidy|clean up|line up|lay out|straighten|stack|cascade)(?: up| out)? (.+?)(?: up| out)?'
        r'(?: (?:by|in|into|as|with)?(?: ?(?:the|a|an))? ?(?:type|kind|time|date|newest first|newest|latest|latest first|most recent first|side by side|row|line|grid|stack|pile|cascade))?$'), CardAct.organize, 1, 0),
    (RegExp(r'^(?:bring|move|send|put|pull) (.+?) (?:to the front|forward|in front|on top)(?: of (?:everything|the others?|the rest))?$'), CardAct.front, 1, 0),
    (RegExp(r'^(?:bring|move|send|put) (.+?) (?:to the back|backwards?|in back|behind)(?: (?:of )?(?:everything|the others?|the rest))?$'), CardAct.back, 1, 0),
    (RegExp(r'^(?:take|pull|move) (.+?) off (?:of )?(?:the |its |their )?docks?$'), CardAct.undock, 1, 0),
    (RegExp(r'^undock (.+)$'), CardAct.undock, 1, 0),
    (RegExp('^dock (.+?) (?:(?:on|to|at|against) )?(?:the )?$_side(?: side| edge| hand side)?\$'), CardAct.dock, 1, 2),
    (RegExp(r'^dock (.+)$'), CardAct.dock, 1, 0),
    (RegExp('^(?:move|put|send|snap|stick|slide)(?: over)? (.+?)(?: over)? (?:to|on|at|against) the (?:(left|right)(?: side| edge| hand side)?|(top|bottom) (?:side|edge))(?: of the screen)?\$'), CardAct.dock, 1, 2),
    // Plain "top" may mean in front of the others; the bottom, and "at the top", are places on the screen.
    (RegExp(r'^(?:move|put|send|snap|stick|slide)(?: over)? (.+?)(?: over| down| up)? (?:(?:to|on|at|against) the (bottom)|at the (top))(?: of the screen)?$'), CardAct.dock, 1, 2),
    (RegExp('^(?:make|turn) (.+?) (?:back )?(?:to )?(?:its |their |the )?(?:normal|regular|original)(?: size)?\$'), CardAct.reset, 1, 0),
    (RegExp(r'^(?:reset|restore) (.+?) (?:back )?(?:to )?(?:(?:its|their|the) )?(?:normal |regular |original )?size$'), CardAct.reset, 1, 0),
    (RegExp(r'^reset (?:the size of )?(.+)$'), CardAct.reset, 1, 0),
    (RegExp('^make (.+?) $_more(?:bigger|larger)\$'), CardAct.bigger, 1, 0),
    (RegExp('^make (.+?) $_more(?:smaller|tinier)\$'), CardAct.smaller, 1, 0),
    (RegExp(r'^(?:enlarge|grow|blow up) (.+)$'), CardAct.bigger, 1, 0),
    (RegExp(r'^shrink (.+)$'), CardAct.smaller, 1, 0),
    (RegExp(r'^(?:make|put|open|show|bring up|turn) (?:me )?(.+?)(?: up)?(?: in| to| into)? fullscreen$'), CardAct.open, 1, 0),
    (RegExp(r'^(?:take|put) (.+?) (?:away|off|down)(?: the (?:screen|table))?$'), CardAct.close, 1, 0),
    (RegExp(r'^(?:get rid of|take (?:away|off|down)|put away) (.+)$'), CardAct.close, 1, 0),
    (RegExp(r'^(?:close|hide|remove|delete|dismiss|clear)(?: out| down| away| off)? (.+?)(?: (?:from|off) the (?:screen|table))?$'), CardAct.close, 1, 0),
    (RegExp(r'^(?:bring|open) (?:back |up )(.+)$'), CardAct.unfold, 1, 0),
    (RegExp(r'^bring (.+) back$'), CardAct.unfold, 1, 0),
    (RegExp(r'^(?:unfold|unminimi[sz]e|restore|reopen) (.+)$'), CardAct.unfold, 1, 0),
    (RegExp(r'^(?:minimi[sz]e|fold|collapse)(?: up| down)? (.+?)(?: up| down)?$'), CardAct.fold, 1, 0),
    (RegExp(r'^(?:duplicate|copy|make (?:a |another )?cop(?:y|ies) of) (.+)$'), CardAct.duplicate, 1, 0),
    (RegExp(r'^(?:open|show|expand|fullscreen|pull up|bring up) (?:me )?(.+?)(?: up)?$'), CardAct.open, 1, 0),
  ];
}

class _Clause {
  const _Clause(this.act, this.set, {this.edge, required this.verb});
  final CardAct act;
  final _Set set;
  final String? edge;
  final String verb;
}

/// One named thing: a number of a kind, the one in front of a kind, or all of a kind.
class _One {
  const _One({this.kind, this.number, this.front = false, this.all = false});
  final String? kind;

  /// -1 is the last.
  final int? number;
  final bool front, all;
  _One orKind(String? k) => _One(kind: kind ?? k, number: number, front: front, all: all);
}

/// Which cards were named.
class _Set {
  const _Set(
      {this.items = const [],
      this.but = false,
      this.both = false,
      this.count = 0,
      this.head = 0,
      this.tail = 0,
      this.kind,
      this.saidCard = false,
      this.mine = false,
      this.ambiguous = false,
      this.back = false,
      this.bareKind = false});
  final List<_One> items;

  /// All of [kind] except [items].
  final bool but;
  final bool both;

  /// "These four": all of them, when there are that many.
  final int count;

  /// The first or last so many.
  final int head, tail;
  final String? kind;
  final bool saidCard, mine, ambiguous;

  /// "It", "them": what the command before this one was about.
  final bool back;

  /// Only a kind ("the picture"), with no number and no "this".
  final bool bareKind;

  bool get all => but || items.any((i) => i.all);
  bool get last => items.any((i) => i.number == -1) || tail > 0;

  /// The answer to "Which one?" is about the kind the question was about.
  _Set orKind(String? k) => _Set(
      items: [for (final i in items) i.orKind(kind ?? k)],
      but: but,
      both: both,
      count: count,
      head: head,
      tail: tail,
      kind: kind ?? k,
      saidCard: true,
      mine: mine);

  static const _numbers = {
    'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  };
  static const _ordinals = {
    'first': 1, 'second': 2, 'third': 3, 'fourth': 4, 'fifth': 5, 'sixth': 6, 'seventh': 7, 'eighth': 8, 'ninth': 9, 'tenth': 10,
    '1st': 1, '2nd': 2, '3rd': 3, '4th': 4, '5th': 5, '6th': 6, '7th': 7, '8th': 8, '9th': 9, '10th': 10,
    'last': -1, 'newest': -1, 'latest': -1,
  };

  /// What each kind of card is called. An empty name is a card of any kind.
  static const _kinds = {
    'picture': 'picture', 'photo': 'picture', 'image': 'picture', 'pic': 'picture', 'drawing': 'picture',
    'sound': 'sound', 'song': 'song', 'tune': 'song', 'audio': 'audio', 'music': 'song', 'recording': 'recording', 'code': 'code', 'document': 'document', 'doc': 'document',
    'office': 'office', 'word': 'word', 'excel': 'excel', 'powerpoint': 'powerpoint', 'pdf': 'pdf',
    'chart': 'chart', 'graph': 'chart', 'file': 'file', 'folder': 'file', 'queue': 'queue', 'detail': 'details', 'details': 'details',
    'video': 'video', 'map': 'map', 'table': 'table', 'list': 'list', 'workflow': 'workflow', 'soundreview': 'sound review',
    'card': '', 'window': '', 'popup': '', 'result': '',
  };

  static ({String? kind, bool many})? _kindOf(String w) {
    final one = _kinds[w];
    if (one != null) return (kind: one.isEmpty ? null : one, many: false);
    final many = w.endsWith('s') ? _kinds[w.substring(0, w.length - 1)] : null;
    return many == null ? null : (kind: many.isEmpty ? null : many, many: true);
  }

  static int? _number(String w) => _numbers[w] ?? (RegExp(r'^\d{1,2}$').hasMatch(w) ? int.parse(w) : null);

  /// Every word of [words] has to fit, or it names no cards. [answering]: "one" alone is a number.
  static _Set? parse(String words, {bool answering = false}) {
    final w = words.split(' ').where((x) => x.isNotEmpty && x != 'of').toList();
    if (w.isEmpty) return null;
    final saidCard = w.any((x) => _kinds[x] == '' || (x.endsWith('s') && _kinds[x.substring(0, x.length - 1)] == ''));
    final mine = w.contains('my');
    var i = 0;
    bool take(Set<String> any) {
      if (i < w.length && any.contains(w[i])) {
        i++;
        return true;
      }
      return false;
    }

    const small = {'the', 'my', 'these', 'those', 'them', 'our'};

    // "It", "that one", "this card", "the sound in front", "the top card".
    final pointed = RegExp(r'^(it|this|that|(?:this|that|the (?:current|top|front|open|other)) (\w+)|the (\w+) (?:in front|on top))$').firstMatch(words);
    if (pointed != null) {
      final noun = pointed[2] ?? pointed[3];
      final k = noun == null || noun == 'one' ? (kind: null, many: false) : _kindOf(noun);
      if (k == null || k.many) return null;
      return _Set(items: [_One(kind: k.kind, front: true)], kind: k.kind, saidCard: saidCard, back: noun == null);
    }
    if (const {'them', 'these', 'those', 'them all', 'all them', 'all', 'all those', 'all these'}.contains(w.join(' '))) {
      return _Set(items: const [_One(all: true)], back: !w.contains('all'));
    }

    // "Everything but the second one", "all the sounds except sound two", "all my cards".
    if (w.first == 'both') {
      i = 1;
      while (take(small)) {}
      String? kind;
      if (i < w.length) {
        final k = _kindOf(w[i++]);
        if (k == null) return null;
        kind = k.kind;
      }
      return i == w.length ? _Set(both: true, kind: kind, saidCard: saidCard) : null;
    }
    // "These four pictures", "all three", "the two sounds".
    final counted = RegExp(r'^(?:all |all the |all my |these |those |the |my |all these |all those )(\w+)(?: (\w+))?$').firstMatch(w.join(' '));
    if (counted != null && _kindOf(counted[1]!) == null) {
      final n = _number(counted[1]!);
      final k = counted[2] == null || counted[2] == 'ones' ? (kind: null, many: true) : _kindOf(counted[2]!);
      if (n != null && n > 1 && k != null) return _Set(count: n, kind: k.kind, saidCard: saidCard, mine: mine);
    }
    if (const {'all', 'every', 'each', 'everything'}.contains(w.first)) {
      i = 1;
      while (take(small)) {}
      String? kind;
      var named = false;
      if (i < w.length) {
        final k = _kindOf(w[i]);
        if (k != null) {
          i++;
          kind = k.kind;
          named = true;
        } else if (w[i] == 'one' || w[i] == 'single') {
          i++;
        }
      }
      while (take(small)) {}
      if (i == w.length) return named ? _Set(items: [_One(kind: kind, all: true)], kind: kind, saidCard: saidCard, mine: mine) : null;
      if (!take(const {'but', 'except'})) return null;
      take(const {'for'});
      final kept = parse(w.sublist(i).join(' '), answering: true);
      if (kept == null || kept.but || kept.both || kept.ambiguous || kept.all) return null;
      if (kept.tail > 0 || kept.head > 0) {
        return _Set(but: true, head: kept.head, tail: kept.tail, kind: kind ?? kept.kind, saidCard: saidCard);
      }
      return _Set(but: true, items: [for (final x in kept.items) x.orKind(kind)], kind: kind, saidCard: saidCard);
    }

    // "The last two", "the first three sounds".
    final some = RegExp(r'^(?:the |my )?(first|last|newest|latest) (\w+)(?: (\w+))?$').firstMatch(words);
    if (some != null) {
      final n = _number(some[2]!);
      if (n != null && n > 1) {
        final k = some[3] == null ? (kind: null, many: true) : (some[3] == 'ones' ? (kind: null, many: true) : _kindOf(some[3]!));
        if (k == null) return null;
        return some[1] == 'first'
            ? _Set(head: n, kind: k.kind, saidCard: saidCard, mine: mine)
            : _Set(tail: n, kind: k.kind, saidCard: saidCard, mine: mine);
      }
    }

    // "A card", "one", "one of the pictures": she has to ask which.
    final any = RegExp(r'^(?:a|an|any|some|one)(?: (?:the|my|these|those|them))?(?: (\w+))?$').firstMatch(w.join(' '));
    if (any != null && !(answering && w.length == 1)) {
      final k = any[1] == null || any[1] == 'one' ? (kind: null, many: false) : _kindOf(any[1]!);
      if (k == null) return null;
      return _Set(ambiguous: true, kind: k.kind, saidCard: saidCard);
    }

    // A list: "sounds one and two", "the first, third and fifth", "picture 1 and the document",
    // "cards 2 through 4".
    final items = <_One>[];
    final ordinal = <bool>[]; // for "the first and second sound": the kind comes last
    String? carried;
    var bare = false, join = false, through = false, any2 = false;
    while (i < w.length) {
      while (take(small) || take(const {'number', 'numbers'})) {}
      if (i >= w.length) return null;
      final k = _kindOf(w[i]);
      _One one;
      var wasOrdinal = false;
      if (_ordinals[w[i]] case final n?) {
        i++;
        String? kind;
        if (i < w.length) {
          final after = _kindOf(w[i]);
          if (after != null) {
            i++;
            kind = after.kind;
            carried = kind ?? carried;
            if (kind != null) {
              for (var j = items.length - 1; j >= 0 && ordinal[j] && items[j].kind == null; j--) {
                items[j] = items[j].orKind(kind);
              }
            }
          } else {
            take(const {'one', 'ones'});
          }
        }
        wasOrdinal = true;
        one = _One(kind: kind, number: n);
      } else if (k != null) {
        i++;
        final cards = i < w.length && w[i] == 'cards'; // "my sound cards" is all of them
        take(const {'card', 'cards'}); // "code card 2"
        take(const {'number', 'numbers'});
        carried = k.kind;
        // "Picture to" is "picture two" misheard; only a number can follow a kind.
        final n = i >= w.length ? null : _number(w[i]) ?? (const {'to', 'too'}.contains(w[i]) && (i + 1 == w.length || w[i + 1] == 'and' || w[i + 1] == ',') ? 2 : (w[i] == 'for' ? 4 : null));
        if (n != null) {
          i++;
          take(const {'card'});
          one = _One(kind: k.kind, number: n);
        } else {
          bare = true;
          one = _One(kind: k.kind, all: k.many || cards, front: !k.many && !cards);
        }
      } else if (_number(w[i]) case final n?) {
        i++;
        one = _One(kind: carried, number: n);
        any2 = any2 || n == 1;
      } else {
        return null;
      }
      if (through && items.isNotEmpty) {
        final a = items.last, b = one;
        if (a.number == null || b.number == null || (b.number! > 0 && b.number! - a.number! > 12)) return null;
        if (b.number == -1) {
          items.addAll([for (var n = a.number! + 1; n <= 12; n++) _One(kind: a.kind ?? b.kind, number: -100 - n)]);
        } else {
          final lo = math.min(a.number!, b.number!), hi = math.max(a.number!, b.number!);
          items.removeLast();
          items.addAll([for (var n = lo; n <= hi; n++) _One(kind: a.kind ?? b.kind, number: n)]);
        }
        while (ordinal.length < items.length) {
          ordinal.add(wasOrdinal);
        }
        through = false;
      } else {
        items.add(one);
        ordinal.add(wasOrdinal);
      }
      if (i == w.length) {
        join = false;
        break;
      }
      if (take(const {'through', 'thru', 'to', 'until'})) {
        through = true;
      } else {
        join = false;
        while (take(const {',', 'and', 'plus', 'also', 'then', 'or'})) {
          join = true;
        }
        if (!join) return null;
      }
      if (i == w.length) return null;
    }
    if (join || through || items.isEmpty) return null;
    final kinds = {for (final x in items) x.kind};
    return _Set(
      items: items,
      kind: kinds.length == 1 ? kinds.single : null,
      saidCard: saidCard,
      mine: mine,
      bareKind: bare && items.length == 1,
    );
  }
}

class _Found {
  const _Found(this.cards, {this.ask = false, this.say});
  final List<CardRef> cards;
  final bool ask;
  final String? say;
}

class _Table {
  _Table(this.opened, this.front);
  final List<CardRef> opened;
  final String? front;

  List<CardRef> of(String? kind) => kind == null
      ? opened
      : [for (final c in opened) if (c.kind == kind || c.subtype == kind || (kind == 'document' && c.kind == 'office') || (kind == 'audio' && const {'recording', 'song', 'sound'}.contains(c.kind))) c];

  CardRef? _frontOf(String? kind) {
    final all = of(kind);
    if (all.isEmpty) return null;
    for (final c in all) {
      if (c.key == front) return c;
    }
    return all.last;
  }

  _Found _short(String? kind, int n) {
    final all = of(kind), noun = kind ?? 'card';
    if (all.isEmpty) return _Found(const [], say: n == 0 ? null : 'There is no $noun card open.'.replaceFirst('card card', 'card'));
    final many = CardTalk._noPlural.contains(noun) ? '$noun cards' : '${noun}s';
    return _Found(const [], say: all.length == 1 ? 'There is only one $noun${kind == null ? '' : ' card'} open.' : 'There are only ${all.length} $many open.');
  }

  _Found find(_Set set) {
    final all = of(set.kind);
    if (set.ambiguous) return all.isEmpty ? _short(set.kind, 0) : all.length == 1 ? _Found(all) : const _Found([], ask: true);
    if (set.count > 0) {
      if (all.length < set.count) return _short(set.kind, set.count);
      return all.length == set.count ? _Found(all) : const _Found([], ask: true);
    }
    if (set.both) {
      if (all.length < 2) return _short(set.kind, 2);
      return all.length == 2 ? _Found(all) : const _Found([], ask: true);
    }
    if (set.head > 0 || set.tail > 0) {
      if (all.isEmpty) return _short(set.kind, 2);
      final n = math.min(set.head + set.tail, all.length);
      final these = set.head > 0 ? all.sublist(0, n) : all.sublist(all.length - n);
      return _Found(set.but ? [for (final c in all) if (!these.contains(c)) c] : these);
    }
    final out = <CardRef>[];
    for (final one in set.items) {
      final mine = of(one.kind);
      if (one.all) {
        out.addAll(mine);
        if (mine.isEmpty && set.items.length > 1) return _short(one.kind, 1);
      } else if (one.front) {
        final c = _frontOf(one.kind);
        if (c == null) return _short(one.kind, set.items.length > 1 ? 1 : 0);
        out.add(c);
      } else {
        var n = one.number!;
        // "Two through the last": as many as there are.
        if (n < -100) {
          n = -n - 100;
          if (n > mine.length) continue;
        }
        if (mine.isEmpty) return _short(one.kind, set.items.length > 1 ? 1 : 0);
        if (n == -1) n = mine.length;
        if (n < 1 || n > mine.length) return _short(one.kind, n);
        out.add(mine[n - 1]);
      }
    }
    final picked = [for (final c in opened) if (out.contains(c)) c];
    if (!set.but) return _Found(picked);
    final left = [for (final c in all) if (!picked.contains(c)) c];
    return _Found(left, say: left.isEmpty ? 'That is the only one open.' : null);
  }
}
