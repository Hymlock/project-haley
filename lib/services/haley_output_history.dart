// Output history: everything Haley made (pictures, sounds, songs, recordings, videos,
// documents, code, workflows) as links in time order, like a browser history.
//
// Owner's rules (Dec 6, 2026): newest first on the Haley screen, "see all" grouped by day,
// kept until cleared, a retention setting (forever, 30 days, 7 days), single links can be
// removed, and removing or expiring a link NEVER deletes the thing itself. The made files
// stay in Haley's library until the owner deletes them specifically.
//
// Nothing is copied here: the history is read from the places the outputs already live
// (the private picture and audio catalogs and the Haley library), minus the links the owner
// removed.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_document_tools.dart' show HaleyDocumentTools;
import 'haley_files.dart';
import 'haley_filing.dart';
import 'haley_media_control.dart';
import 'haley_intercepts.dart';
import 'haley_library.dart';
import 'haley_photo_search.dart' show HaleyPhotoSearch;
import 'haley_media_studio_engine.dart' show haleyStudio;
import 'haley_run.dart';
import 'haley_storage.dart';
import 'haley_experience.dart';
import 'haley_name_match.dart';

enum OutputKind {
  picture('picture', ['picture', 'pictures', 'image', 'images', 'photo', 'photos', 'drawing']),
  sound('sound', ['sound', 'sounds', 'sound effect', 'sound effects', 'sound file', 'sound files', 'soundbite', 'soundbites', 'sound bite', 'sound bites', 'audio', 'audio files']),
  song('song', ['song', 'songs', 'music', 'tune', 'tunes', 'track', 'tracks']),
  recording('recording', ['recording', 'recordings', 'voice memo', 'memo']),
  video('video', ['video', 'videos', 'clip']),
  document('document', ['document', 'documents', 'file', 'spreadsheet', 'chart', 'pdf']),
  code('code', ['code', 'web page', 'website', 'project']),
  workflow('workflow', ['workflow', 'workflows', 'pipeline']),
  steps('steps', ['steps', 'queue card', 'queue cards', 'queue', 'run', 'runs']);

  const OutputKind(this.word, this.words);
  final String word;
  final List<String> words;
}

class OutputLink {
  const OutputLink({required this.id, required this.kind, required this.title, required this.at, this.path, this.catalogId, this.version, this.copyOf = ''});

  /// Stable across reads: "<source>:<its id>".
  final String id;
  final OutputKind kind;
  final String title;
  final DateTime at;

  /// For a file in the library: the made thing it is a copy of ("pictures:g123"), when there is one.
  final String copyOf;

  /// A file in the Haley library, when the output is one.
  final String? path;

  /// An entry in a private catalog (pictures, audio), when the output is one.
  final Object? catalogId;
  final Object? version;

  /// One preview lookup for both the wake card and the foreground viewer.
  /// The output may have disappeared since history was listed.
  Future<Uint8List?> pictureBytes() async {
    if (kind != OutputKind.picture) return null;
    try {
      final data = catalogId != null
          ? await const MethodChannel('com.local.haley/generated_images')
              .invokeMethod<Object?>('preview', {'id': catalogId, 'version': version})
          : path == null ? null : await File(path!).readAsBytes();
      return data is Uint8List && data.isNotEmpty ? data : null;
    } on FileSystemException {
      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

typedef OutputSource = Future<List<OutputLink>> Function();

/// What a spoken history request asks for.
class OutputAsk {
  const OutputAsk({this.kind, this.day, this.open = false});
  final OutputKind? kind;

  /// Midnight of the day asked for; null means any day.
  final DateTime? day;

  /// "show me the picture from yesterday" opens it; "what did you make today" lists.
  final bool open;
}

class HaleyOutputHistory extends ChangeNotifier {
  HaleyOutputHistory({List<OutputSource>? sources, DateTime Function()? clock})
      : _sources = sources ?? [_catalog('pictures', 'com.local.haley/generated_images', OutputKind.picture), _catalog('audio', 'com.local.haley/generated_audio', OutputKind.sound), _library, _studio, _runs],
        _clock = clock ?? DateTime.now;

  static final HaleyOutputHistory instance = HaleyOutputHistory();

  /// Plays a catalog sound or song ("play" on generated_audio); a test replaces it.
  Future<Object?> Function(String method, [Object? args]) audioCall =
      const MethodChannel('com.local.haley/generated_audio').invokeMethod<Object?>;

  /// Opens a file in the Haley library with Haley Files; a test replaces it.
  Future<bool> Function(String path) openPath = (path) async {
    try {
      final said = await HaleyFiles.instance.execute('open', path);
      HaleyOutputHistory.lastChose = said == HaleyFiles.chooser;
      return said != HaleyFiles.noApp;
    } on Object {
      return false;
    }
  };

  /// What the last spoken list named, in order, so "play number 2" and "open the second one"
  /// mean the same thing the owner just heard.
  List<OutputLink> _lastListed = const [];
  DateTime? _listedAt;

  /// The last list, for two minutes after it was spoken (so "open the second one" later means a card).
  List<OutputLink> get lastListed =>
      _listedAt != null && _clock().difference(_listedAt!) < const Duration(minutes: 2) ? _lastListed : const [];

  // "Play the country song about trucks", "play my last song", "play number 2",
  // "listen to the sound I made", "open the song about trucks", "show me the second one".
  static final _actOn = RegExp(
      r"^(?:please )?(?:can you |could you )?(play|listen to|hear|open|show(?: me)?|pull up|bring up)\b(?: me)? (.+)$");
  static final _ordinal = {'first': 1, 'second': 2, 'third': 3, 'fourth': 4, 'fifth': 5, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8};
  static final _number = RegExp(r"\b(?:number (\d+|one|two|three|four|five|six|seven|eight)|(first|second|third|fourth|fifth) one|the (first|second|third|fourth|fifth))\b");
  static final _topic = RegExp(r"\b(?:about|of|called|named|titled|with)\b (.+)$");
  static const _stop = {'the', 'a', 'an', 'my', 'that', 'this', 'i', 'you', 'made', 'make', 'generated', 'created', 'one', 'song', 'sound', 'picture', 'it'};

  // A plain named sound may be in the phone player OR Haley's own history.
  // Only an exact/whole-word sound-title match claims it here. Otherwise the
  // same phone-player path as a music request may take it.
  static final _namedSounds = RegExp(r"^(?:play|put on|listen to) (?:some |the )?([\p{L}\p{N} '-]{2,45}) sounds?$", unicode: true);
  Future<HaleyTurnResult?> _playNamedSound(String topic, String said, bool Function() active) async {
    if (!active()) return const HaleyTurnResult('Unlock your phone before playing a saved sound.');
    final words = RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(topic).map((m) => m[0]!).toSet();
    final entries = await links();
    if (!active()) return const HaleyTurnResult('I stopped before playing that sound.');
    for (final link in entries) {
      if (link.kind != OutputKind.sound || link.catalogId == null) continue;
      final title = RegExp(r'[\p{L}\p{N}]+', unicode: true)
          .allMatches(_norm(link.title)).map((m) => m[0]!).toSet();
      if (title.containsAll(words)) return _act('play', link, said);
    }
    return null;
  }

  /// The made thing a "play/open ..." request points at, or null when it names none.
  Future<(String verb, OutputLink? link, OutputKind? kind)?> _target(String t) async {
    final m = _actOn.firstMatch(t);
    if (m == null) return null;
    final verb = m.group(1)!.startsWith('play') || m.group(1)!.startsWith('listen') || m.group(1) == 'hear' ? 'play' : 'open';
    final rest = m.group(2)!;
    OutputKind? kind;
    for (final k in OutputKind.values) {
      if (k == OutputKind.steps) continue;
      if (k.words.any((w) => RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(rest))) {
        kind = k;
        break;
      }
    }
    final n = _number.firstMatch(rest);
    final refersBack = n != null || RegExp(r"^(?:it|that|that one|this one|the last one|it again)$").hasMatch(rest);
    // Only made things: a kind, or a reference to what was just listed. "Open Pandora" and
    // "play some jazz" are someone else's.
    if (kind == null && !(refersBack && lastListed.isNotEmpty)) return null;
    final made = kind == null || RegExp(r"\b(?:last|latest|newest|recent|i made|you made|we made|i generated|you generated|i recorded|about|called|named|titled|number|first|second|third|fourth|fifth|that|this|my)\b").hasMatch(rest);
    if (!made) return null;
    if (n != null && lastListed.isNotEmpty) {
      final raw = n.group(1) ?? n.group(2) ?? n.group(3)!;
      final i = (int.tryParse(raw) ?? _ordinal[raw] ?? 0) - 1;
      final picked = i >= 0 && i < lastListed.length ? lastListed[i] : null;
      // "The second song" from a mixed list must be a song.
      final fits = picked == null || kind == null || picked.kind == kind || (kind == OutputKind.sound && picked.kind == OutputKind.song);
      return (verb, fits ? picked : null, kind);
    }
    if (kind == null) return (verb, lastListed.first, kind);
    var found = (await links()).where((l) => l.kind == kind || (kind == OutputKind.sound && l.kind == OutputKind.song)).toList();
    final topic = _topic.firstMatch(rest)?.group(1);
    if (topic != null) {
      final words = topic.split(' ').where((w) => w.length > 2 && !_stop.contains(w)).toList();
      final hits = found.where((l) => words.every((w) => l.title.toLowerCase().contains(w))).toList();
      found = hits.isNotEmpty ? hits : found.where((l) => words.any((w) => l.title.toLowerCase().contains(w))).toList();
    }
    return (verb, found.isEmpty ? null : found.first, kind);
  }

  /// Plays or opens one made thing. Audio from the catalog plays on the phone's speaker;
  /// a file in the library opens in Haley Files; anything else opens on Haley's screen.
  Future<HaleyTurnResult?> _actAnswer(String t) async {
    final target = await _target(t);
    if (target == null) return null;
    final (verb, link, kind) = target;
    if (link == null) {
      if (kind == null && lastListed.isNotEmpty) return _whichMade((l) => _act(verb, l, t));
      return HaleyTurnResult(kind == null ? 'Ask what I have made to hear the list.' : "I couldn't find that ${kind.word}. Ask what ${kind.word}s I've made to hear the list.");
    }
    return _act(verb, link, t);
  }

  /// No one of them was named: those just listed, as choices. Only for this request.
  HaleyTurnResult _whichMade(Future<HaleyTurnResult> Function(OutputLink link) act) {
    final of = lastListed.take(6).toList();
    final labels = HaleyNameMatch.unique([for (final l in of) l.title]), names = HaleyNameMatch.instance;
    return HaleyTurnResult(names.ask('made', 'that', labels, (pick) async {
      final r = await act(of[labels.indexOf(pick)]);
      names.did(r.result);
      return r.spoken;
    }, keep: false));
  }

  Future<HaleyTurnResult> _act(String verb, OutputLink link, String t) async {
    _remember(link);
    final audio = link.kind == OutputKind.sound || link.kind == OutputKind.song || link.kind == OutputKind.recording;
    if (verb == 'play' && !audio) return HaleyTurnResult('${link.title} is a ${link.kind.word}, so I opened it instead.', result: await _open(link) ? null : _there(t));
    // "Show my last three sounds" shows them, each on its card. It started the newest song instead
    // (owner's phone, Dec 12): only "play" and "listen" make a sound.
    if (audio && verb == 'open' && onCard && link.catalogId != null) {
      final n = RegExp(r'\b(?:last|latest|newest|recent) (\d|two|three|four|five|six)\b').firstMatch(t)?[1];
      final count = n == null ? 1 : int.tryParse(n) ?? _ordinal[n]!;
      return HaleyTurnResult(count == 1 ? 'Here is ${link.title}.' : 'Here are your newest sounds.',
          result: count == 1 ? {'sound': link.catalogId, 'title': link.title, 'version': link.version} : {'sounds': count});
    }
    if (audio && (verb == 'play' || present == null) && link.catalogId != null) {
      final ok = await audioCall('play', {'id': link.catalogId, 'version': link.version}).then((r) => r == true, onError: (Object _) => false);
      return HaleyTurnResult(ok ? 'Playing ${link.title}.' : "I couldn't play ${link.title}.");
    }
    return _shown(link, await _open(link), t);
  }

  // ------------------------------------------------------------- delete, rename, share
  // "Delete the song about trucks", "rename my last picture to Fox", "share number 2",
  // "call it Highway" (the one just played, opened or listed). Deleting reads back first.

  static final _manage = RegExp(
      r"^(?:please )?(?:can you |could you )?(delete|remove|erase|trash|get rid of|throw away|share|send|rename|call|name)\b (.+?)(?: (?:to|as) (.+))?$");

  /// Calls a private catalog (generated_images or generated_audio); a test replaces it.
  Future<Object?> Function(String channel, String method, Map<String, Object?> args) catalogCall =
      (channel, method, args) => MethodChannel(channel).invokeMethod<Object?>(method, args);

  /// The made thing last played, opened, renamed or listed, for "call it ..." and "share it".
  OutputLink? _lastLink;
  DateTime? _lastLinkAt;
  OutputLink? get _recent =>
      _lastLinkAt != null && _clock().difference(_lastLinkAt!) < const Duration(minutes: 2) ? _lastLink : null;
  void _remember(OutputLink link) {
    _lastLink = link;
    _lastLinkAt = _clock();
  }


  static final _shareWith = RegExp(r"^(?:please )?share (?:this(?: one)?|that(?: one)?|it) with ([a-z][a-z .'-]{0,59})[.!?]*$");
  static bool wantsNamedShare(String text) => _shareWith.hasMatch(text.trim().toLowerCase());

  ({String verb, String rest, String? to})? _manageFor(String t) {
    final recipient = _shareWith.firstMatch(t)?.group(1)?.trim();
    if (recipient != null && recipient.isNotEmpty) {
      // A named recipient is a cue to review the artifact. Haley never
      // resolves or fills the recipient on Android's chooser.
      return (verb: 'share', rest: 'it', to: recipient);
    }
    final picture = RegExp(r'^(save|share) (?:the |my )?(?:last|latest|newest) (?:generated )?(?:picture|image|drawing)(?: you made)?$').firstMatch(t);
    if (picture != null) return (verb: picture[1]!,rest:'my last picture',to:null);
    final m = _manage.firstMatch(t);
    if (m == null) return null;
    var verb = m.group(1)!;
    verb = const {'send': 'share', 'call': 'rename', 'name': 'rename'}[verb] ??
        ({'delete', 'remove', 'erase', 'trash', 'get rid of', 'throw away'}.contains(verb) ? 'delete' : verb);
    final rest = m.group(2)!;
    final to = m.group(3);
    if (verb == 'rename' && to == null && m.group(1) != 'call' && m.group(1) != 'name') return null;
    // "Call it Highway" has no "to": the name follows "it".
    if ((m.group(1) == 'call' || m.group(1) == 'name') && to == null) {
      final it = RegExp(r'^(?:it|that|that one|this one)\s+(.+)$').firstMatch(rest);
      if (it == null || _recent == null) return null;
      return (verb: 'rename', rest: 'it', to: it.group(1));
    }
    final back = RegExp(r'^(?:it|that|that one|this one)$').hasMatch(rest);
    if (back) return _recent == null && lastListed.isEmpty ? null : (verb: verb, rest: rest, to: to);
    final kindNamed = OutputKind.values.any((k) => k != OutputKind.steps && k.words.any((w) => RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(rest)));
    // A made thing named exactly: a topic, a number from the list, or the newest. Plain "delete
    // that picture" stays with the library and the picture card.
    final exact = RegExp(r"\b(?:last|latest|newest|about|called|named|titled|number|first|second|third|fourth|fifth|i made|you made)\b").hasMatch(rest);
    if (_number.hasMatch(rest) && lastListed.isNotEmpty) return (verb: verb, rest: rest, to: to);
    return kindNamed && exact ? (verb: verb, rest: rest, to: to) : null;
  }

  static const _changeEnded = HaleyTurnResult('That made-item request ended. Ask again.');
  Future<HaleyTurnResult?> _manageAnswer(({String verb, String rest, String? to}) m, bool Function() active) async {
    if (!active()) return _changeEnded;
    OutputLink? link;
    if (RegExp(r'^(?:it|that|that one|this one)$').hasMatch(m.rest)) {
      final list = lastListed, recent = _recent;
      final newerList = list.isNotEmpty && (_lastLinkAt == null || !_listedAt!.isBefore(_lastLinkAt!));
      if (m.verb == 'share' && (recent == null || newerList)) {
        if (list.length > 1) return _whichMade((l) => _manageOne(m, l, active));
        link = list.isEmpty ? null : list.single;
      } else {
        link = recent ?? (list.isNotEmpty ? list.first : null);
      }
    } else {
      final target = await _target('open ${m.rest}');
      if (!active()) return _changeEnded;
      if (target == null) return null;
      link = target.$2;
      if (link == null) {
        if (target.$3 == null && lastListed.isNotEmpty) return _whichMade((l) => _manageOne(m, l, active));
        return HaleyTurnResult(target.$3 == null ? 'Ask what I have made to hear the list.' : "I couldn't find that ${target.$3!.word}. Ask what ${target.$3!.word}s I've made to hear the list.");
      }
    }
    return link == null ? const HaleyTurnResult('Ask what I have made to hear the list, then say its number.') : _manageOne(m, link, active);
  }

  Future<HaleyTurnResult> _manageOne(({String verb, String rest, String? to}) m, OutputLink link, bool Function() active) async {
    if (!active()) return _changeEnded;
    if (link.kind == OutputKind.steps) return const HaleyTurnResult('That is a task card. Say remove it from my history to drop it from the list.');
    _remember(link);
    switch (m.verb) {
      case 'save':
        final bytes = await link.pictureBytes();
        if (!active()) return _changeEnded;
        if (bytes == null) return const HaleyTurnResult('That picture is no longer available.');
        try {
          final place = await const MethodChannel('com.local.haley/generated_images').invokeMethod<String>('saveToPictures', bytes);
          if (place != null && place.isNotEmpty) return HaleyTurnResult('I saved a copy to $place.');
        } on Object {
          // No acknowledgement from the same save action used by the viewer.
        }
        return const HaleyTurnResult('I could not confirm a saved copy. Check your Pictures folder.');
      case 'delete':
        final lasting = link.catalogId != null || _isStudio(link) ? ' This cannot be undone.' : ' It goes to the trash.';
        return HaleyTurnResult(HaleyDocumentTools.instance.holdConfirm(
            'Delete the ${link.kind.word} ${link.title}?$lasting Say yes to delete it.',
            verbs: const {'delete', 'remove'}, always: 'made.delete', run: () => _delete(link), cancel: 'Okay, I kept it.', stillActive: active));
      case 'rename':
        final name = (m.to ?? '').trim();
        if (name.isEmpty || name.length > 120) return const HaleyTurnResult('What should I call it?');
        return HaleyTurnResult(await _rename(link, name));
      default:
        if (m.to != null) {
          return HaleyTurnResult(HaleyDocumentTools.instance.holdConfirm(
              'Open the share sheet for ${link.title}? Say yes, then choose the recipient yourself.',
              verbs: const {'share'}, always: null, run: () => _share(link),
              cancel: 'Okay, nothing was shared.', stillActive: active));
        }
        return HaleyTurnResult(await _share(link));
    }
  }

  Future<void> Function(String id, String name) renameCopy = (id, name) async {
    if (!HaleyFiling.serving) return;
    final lib = HaleyFiling.instance.lib, copy = await HaleyFiling.instance.copyOf(id);
    if (copy != null) await lib.renameItem(copy, name);
  };

  /// The copy in the owner's folder goes to the trash with the thing itself; a test replaces it.
  Future<void> Function(String id) dropCopy = (id) => HaleyFiling.serving ? HaleyFiling.instance.drop(id) : Future.value();

  static bool _isStudio(OutputLink l) => l.id.startsWith('studio:');
  static String? _shared(String path) {
    final m = RegExp(r'^/storage/emulated/0/(.+)$').firstMatch(path) ?? RegExp(r'^/sdcard/(.+)$').firstMatch(path);
    return m?.group(1);
  }

  String _channelOf(OutputLink l) =>
      l.id.startsWith('pictures:') ? 'com.local.haley/generated_images' : 'com.local.haley/generated_audio';

  Future<String> _delete(OutputLink link) async {
    try {
      if (link.catalogId != null) {
        final ok = await catalogCall(_channelOf(link), 'forget', {'id': link.catalogId, 'version': link.version});
        if (ok != true) return "I couldn't delete ${link.title}.${HaleyExperience.locked ? ' Unlock the phone and ask me again.' : ''}";
        await dropCopy(link.id);
      } else if (_isStudio(link) && link.path != null) {
        await File(link.id.substring('studio:'.length)).delete();
        await dropCopy(link.id);
      } else if (link.path != null && _shared(link.path!) != null) {
        await HaleyFiles.instance.execute('trash', _shared(link.path!)!, confirmed: true);
      } else {
        return "I can't delete ${link.title}: it is not a file I can reach.";
      }
    } on Object {
      return "I couldn't delete ${link.title}.";
    }
    if (identical(_lastLink, link)) _lastLink = null;
    notifyListeners();
    return link.catalogId != null || _isStudio(link)
        ? 'Deleted ${link.title}.'
        : 'Deleted ${link.title}. It is in the trash; say undo that to bring it back.';
  }

  Future<String> _rename(OutputLink link, String name) async {
    try {
      if (link.catalogId != null) {
        final ok = await catalogCall(_channelOf(link), 'rename', {'id': link.catalogId, 'version': link.version, 'name': name});
        if (ok != true) return "I couldn't rename ${link.title}.${HaleyExperience.locked ? ' Unlock the phone and ask me again.' : ''}";
        await renameCopy(link.id, name);
      } else if (link.path != null) {
        final ext = RegExp(r'\.[A-Za-z0-9]{2,5}$').firstMatch(link.path!)?.group(0) ?? '';
        final clean = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), ' ').trim();
        final shared = _shared(link.path!);
        if (_isStudio(link)) {
          if (!await haleyStudio.renameRecording(link.id.substring('studio:'.length), name)) return "I couldn't rename ${link.title}.";
          await renameCopy(link.id, name);
          final updated = OutputLink(id: link.id, kind: link.kind, title: name, at: link.at, path: link.path);
          if (identical(_lastLink, link)) _lastLink = updated;
          _lastListed = [for (final l in _lastListed) l.id == link.id ? updated : l];
        } else if (shared != null) {
          await HaleyFiles.instance.execute('rename', shared, to: HaleyFiles.child(HaleyFiles.parent(shared), '$clean$ext'), confirmed: true);
        } else {
          return "I can't rename ${link.title}: it is not a file I can reach.";
        }
      } else {
        return "I can't rename ${link.title}: it is not a file I can reach.";
      }
    } on Object {
      return "I couldn't rename ${link.title}.";
    }
    notifyListeners();
    return 'Done. It is called $name now.';
  }

  Future<String> _share(OutputLink link) async {
    try {
      if (link.catalogId != null) {
        final ok = await catalogCall(_channelOf(link), 'share', {'id': link.catalogId, 'version': link.version, 'name': link.title});
        return ok == true ? 'Sharing ${link.title}. Pick where it goes.' : "I couldn't share ${link.title}.${HaleyExperience.locked ? ' Unlock the phone and try again.' : ''}";
      }
      final shared = link.path == null ? null : _shared(link.path!);
      if (shared == null) return 'Keep it in your library first, then I can share it.';
      if (HaleyExperience.locked) return 'Unlock the phone to share ${link.title}.';
      final receipt = await HaleyFiles.instance.execute('share', shared, confirmed: true);
      if (receipt != 'Requested Android chooser') return 'I could not open the share sheet for ${link.title}.';
      return 'I asked Android to open the share sheet for ${link.title}. Nothing has been sent.';
    } on Object {
      return "I couldn't share ${link.title}.";
    }
  }

  /// On the wake card (the engine without a screen). What the card cannot show itself opens on her
  /// screen with the request in hand; the owner is never told to go and ask again there.
  bool onCard = false;

  Map<String, Object?>? _there(String t) => onCard ? {'launch': 'haley-app', 'words': t} : null;

  /// Whether the last [openPath] left Android's list of apps showing (nothing open yet).
  static bool lastChose = false;

  HaleyTurnResult _shown(OutputLink link, bool shown, String t) => shown
      ? HaleyTurnResult(lastChose ? 'More than one app on this phone can open ${link.title}. Choose one in Android\'s list.' : 'Here is ${link.title}.')
      : onCard
          ? HaleyTurnResult('Opening ${link.title}.', result: _there(t))
          : HaleyTurnResult("That is ${link.title}. I couldn't open it.");

  Future<bool> _open(OutputLink link) async {
    lastChose = false;
    if (present != null && await present!(link)) return true;
    final path = link.path;
    return path != null && await openPath(path);
  }

  static const hiddenKey = 'haley_output_hidden_v1';
  static const clearedKey = 'haley_output_cleared_before_v1';
  static const retentionKey = 'haley_output_retention_days_v1';
  static const retentionChoices = [0, 30, 7]; // 0 keeps links until the owner clears them

  final List<OutputSource> _sources;
  final DateTime Function() _clock;

  /// Shows one output (set by the Haley screen while it is in front).
  Future<bool> Function(OutputLink link)? present;

  /// Shows the whole list (set by the Haley screen while it is in front).
  Future<bool> Function()? presentAll;

  Future<int> retentionDays() async => (await SharedPreferences.getInstance()).getInt(retentionKey) ?? 0;

  Future<void> setRetentionDays(int days) async {
    await (await SharedPreferences.getInstance()).setInt(retentionKey, retentionChoices.contains(days) ? days : 0);
    notifyListeners();
  }

  /// What has been put in the owner's folder already; a test replaces it.
  Future<Set<String>> Function() filedIds = () => HaleyFiling.instance.filed();

  /// The links, newest first, without the ones the owner removed or that have expired.
  Future<List<OutputLink>> links() async {
    final prefs = await SharedPreferences.getInstance();
    final hidden = (prefs.getStringList(hiddenKey) ?? const <String>[]).toSet();
    final cleared = prefs.getInt(clearedKey) ?? 0;
    final days = prefs.getInt(retentionKey) ?? 0;
    final oldest = days == 0 ? 0 : _clock().subtract(Duration(days: days)).millisecondsSinceEpoch;
    final all = <OutputLink>[];
    for (final source in _sources) {
      try {
        all.addAll(await source());
      } catch (_) {
        // A source that cannot be read now (no Android side, no storage access) adds nothing.
      }
    }
    // A thing and its copy in the owner's folder are one: called what the owner calls the copy, and
    // gone from the list when they delete it there.
    final copies = {for (final l in all) if (l.copyOf.isNotEmpty) l.copyOf: l};
    final filed = all.any((l) => l.id.startsWith('library:')) ? await filedIds() : const <String>{};
    final ids = {for (final l in all) l.id};
    final one = <OutputLink>[
      for (final l in all)
        if (copies[l.id] case final c?)
          OutputLink(id: l.id, kind: c.kind, title: c.title, at: l.at, path: c.path, catalogId: l.catalogId, version: l.version, copyOf: l.id)
        else if (!(filed.contains(l.id) || ids.contains(l.copyOf)))
          l,
    ];
    final seen = <String>{};
    final kept = [
      for (final l in one)
        if (!hidden.contains(l.id) && l.at.millisecondsSinceEpoch > cleared && l.at.millisecondsSinceEpoch >= oldest && seen.add(l.id)) l,
    ]..sort((a, b) => b.at.compareTo(a.at));
    return kept;
  }

  /// Removes one link. The output itself is untouched.
  Future<void> remove(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final hidden = (prefs.getStringList(hiddenKey) ?? const <String>[]).toSet()..add(id);
    await prefs.setStringList(hiddenKey, hidden.toList());
    notifyListeners();
  }

  /// Undo only this dismissal. Clear and retention still take precedence.
  Future<void> restoreLink(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final hidden = (prefs.getStringList(hiddenKey) ?? const <String>[]).toSet();
    if (!hidden.remove(id)) return;
    await prefs.setStringList(hiddenKey, hidden.toList());
    notifyListeners();
  }

  /// Clears the history: every link made up to now is dropped. The outputs are untouched.
  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(clearedKey, _clock().millisecondsSinceEpoch);
    await prefs.remove(hiddenKey);
    notifyListeners();
  }

  /// A new output exists (called after Haley makes something) so open lists refresh.
  void changed() => notifyListeners();

  static DateTime _midnight(DateTime t) => DateTime(t.year, t.month, t.day);

  /// "Today", "Yesterday", or the date, for the "see all" list.
  static String dayLabel(DateTime at, DateTime now) {
    final days = (_midnight(now).difference(_midnight(at)).inHours / 24).round();
    if (days <= 0) return 'Today';
    if (days == 1) return 'Yesterday';
    const months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    return '${months[at.month - 1]} ${at.day}${at.year == now.year ? '' : ', ${at.year}'}';
  }

  /// Links grouped by day label, in the order given (newest first).
  static List<(String, List<OutputLink>)> byDay(List<OutputLink> links, DateTime now) {
    final out = <(String, List<OutputLink>)>[];
    for (final l in links) {
      final label = dayLabel(l.at, now);
      if (out.isEmpty || out.last.$1 != label) out.add((label, []));
      out.last.$2.add(l);
    }
    return out;
  }

  // ------------------------------------------------------------------ voice

  static final _ask = RegExp(
      r"^(?:please )?(?:show|open|find|pull up|bring up|get|what(?:'s| is| was| did)|list)\b.*\b(?:made|make|created|generated|drew|recorded|output history|outputs|history of what)\b"
      r"|^(?:please )?(?:show|open|find|pull up|bring up|get)(?: me)?(?: the| my| that| a)? (?:last |latest |newest )?(?:picture|image|photo|drawing|sound|song|music|recording|voice memo|video|document|spreadsheet|chart|web page|website|workflow)s? (?:from|i made|you made|we made|haley made)\b"
      r"|\b(?:output history|my outputs|things you made|what you made|what have you made)\b"
      // Any way of asking for a list or count of a kind Haley made (owner, Dec 8: "tell me the
      // names of all of the sound files I've generated"): a list or count cue, a kind, and made.
      r"|^(?:please )?(?:can you |could you )?(?:tell me|say|name|read(?: me)?|give me|which|how many|what|list|show me|go through)\b.*\b(?:"
      '$_kindAlt'
      r")\b.*\b(?:made|make|created|generated|drew|recorded|saved|composed|written|wrote)\b"
      r"|^(?:please )?(?:what|which|how many) (?:"
      '$_kindAlt'
      r") (?:do|did) (?:i|we) have\b"
      r"|^(?:please )?(?:list|name) (?:all )?(?:of )?(?:my |the )?(?:"
      '$_kindAlt'
      r")$");

  /// Any everyday wording (owner, Dec 8: "can I get a list of all the files we have
  /// generated" got nothing): a list, see or count cue anywhere, then something Haley made,
  /// said with who made it ("you made", "we have generated", "did you create"). "List my
  /// files" (everything on the phone) has no maker, so it stays with the file tools.
  static final _askAny = RegExp(
      r"\b(?:list|lists|see|show|get|give|tell|which|what|how many|name|read|any|have|got)\b"
      r".*\b(?:you|we|i|haley)\b(?: \w+){0,2} (?:made|make|created|create|generated|generate|drew|draw|recorded|composed|wrote|written)\b");

  static final String _kindAlt = [
    for (final k in OutputKind.values)
      if (k != OutputKind.steps)
        for (final w in k.words) RegExp.escape(w)
  ].join('|');

  /// What the request asks of the history, or null when it is not about it.
  OutputAsk? parse(String text) {
    final t = _askWords(text);
    if (!_ask.hasMatch(t) && !_askAny.hasMatch(t)) return null;
    // "What should I make for dinner tonight" asks for an idea, not for what was made (owner's phone, Dec 10).
    if (!_ask.hasMatch(t) && RegExp(r"\b(?:should|could|can|shall|would|will|might|lets|let's|want to|going to|how (?:do|to|can))\b.*\b(?:make|create|generate|draw)\b").hasMatch(t)) return null;
    OutputKind? kind;
    for (final k in OutputKind.values) {
      if (k.words.any((w) => RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(t))) {
        kind = k;
        break;
      }
    }
    // "The last note I made" is the notes list, not the made-things history (role-play, Dec 9).
    if (kind == null && RegExp(r'\bnotes?\b').hasMatch(t)) return null;
    final today = _midnight(_clock());
    DateTime? day;
    if (t.contains('yesterday')) {
      day = today.subtract(const Duration(days: 1));
    } else if (RegExp(r'\b(?:today|this morning|this afternoon|tonight|earlier)\b').hasMatch(t)) {
      day = today;
    }
    final open = kind != null && RegExp(r'^(?:please )?(?:show|open|pull up|bring up|get|find)\b').hasMatch(t) && !t.contains('history');
    return OutputAsk(kind: kind, day: day, open: open);
  }

  /// These words only list or show what was made: no renaming, deleting or sharing.
  bool looksOnly(String text) => _manageFor(_norm(text)) == null && parse(text) != null;

  // ------------------------------------------------------------- Sentry's photos
  // Kept by Android's side with the phone locked (HaleySentry.java), under this name, in the same
  // private pictures as everything else, so every picture command works on them once they are shown.
  static const sentryName = 'Sentry photo';
  static const _sentryPhotos = r"(?:(?:all|any|of|the|my|your|those|these) )*(last |latest |newest )?(?:(\d{1,2}|two|three|four|five|six) )?(?:sentry|centry)(?:'s)?(?: mode)? (photos?|pictures?|images?|snapshots?)(?: (?:taken|you took|on my phone))?";
  static final _sentryShow = RegExp('^(?:(?:please|can you|could you) )?(?:(?:show|open|pull up|bring up|see|view|find|get|look at|let me see|review)(?: me)? )?$_sentryPhotos(?: please)?\$');
  static final _sentrySaw = RegExp(r'^(?:(?:what|who) did (?:sentry|centry)(?: mode)? (?:see|catch|take|photograph)|did (?:sentry|centry)(?: mode)? (?:see|catch|take) (?:anyone|anything|any photos?|any pictures?)|(?:are there|do you have) any (?:sentry|centry) (?:photos|pictures))$');
  static final _sentryDelete = RegExp('^(?:(?:please|can you|could you) )?(?:delete|remove|erase|trash|clear|get rid of) $_sentryPhotos(?: please)?\$');

  static bool wantsSentry(String text) {
    final t = _norm(text);
    return _sentryShow.hasMatch(t) || _sentrySaw.hasMatch(t) || _sentryDelete.hasMatch(t);
  }

  Future<HaleyTurnResult?> sentryAnswer(String text, {bool Function()? stillActive}) async {
    if (!wantsSentry(text)) return null;
    bool open() => !HaleyExperience.locked && (stillActive?.call() ?? true);
    if (!open()) return const HaleyTurnResult('Unlock the phone first, then ask me again.');
    const channel = 'com.local.haley/generated_images';
    final t = _norm(text);
    final Object? list;
    try {
      list = await catalogCall(channel, 'list', {'limit': 500});
    } on Object {
      return const HaleyTurnResult("I couldn't read Haley's pictures.");
    }
    final all = [for (final e in (list as List? ?? const []).whereType<Map>()) if ('${e['label']}'.startsWith(sentryName)) e];
    if (all.isEmpty) return const HaleyTurnResult('Sentry has not kept any photos.');
    final delete = _sentryDelete.firstMatch(t);
    final m = delete ?? _sentryShow.firstMatch(t);
    final n = m?[2];
    final one = m != null && n == null && !m[3]!.endsWith('s');
    final count = n != null ? int.tryParse(n) ?? _ordinal[n] ?? 1 : one ? 1 : delete != null ? all.length : 4;
    final chosen = all.take(count).toList();
    if (delete != null) {
      final what = chosen.length == 1 ? 'the ${chosen.single['label']}' : 'these ${chosen.length} Sentry photos';
      return HaleyTurnResult(HaleyDocumentTools.instance.holdConfirm('Delete $what? This cannot be undone. Say yes to delete.',
          verbs: const {'delete', 'remove'}, always: 'made.delete', cancel: 'Okay, I kept ${chosen.length == 1 ? 'it' : 'them'}.', stillActive: open, run: () async {
        var gone = 0;
        for (final e in chosen) {
          try {
            if (await catalogCall(channel, 'forget', {'id': e['id'], 'version': e['version']}) == true) {
              gone++;
              await dropCopy('pictures:${e['id']}');
            }
          } on Object catch (_) {}
        }
        HaleyPhotoSearch.clearTable?.call();
        notifyListeners();
        return gone == chosen.length
            ? 'Deleted ${gone == 1 ? 'it' : 'all $gone'}.'
            : 'I deleted $gone of ${chosen.length}. Ask me again for the rest.';
      }));
    }
    final shown = <({Uint8List bytes, String label})>[];
    for (final e in chosen) {
      try {
        final bytes = await catalogCall(channel, 'preview', {'id': e['id'], 'version': e['version']});
        if (bytes is Uint8List && bytes.isNotEmpty) shown.add((bytes: bytes, label: '${e['label']}'));
      } on Object catch (_) {}
    }
    final show = HaleyPhotoSearch.showOnTable;
    if (shown.isEmpty || show == null || !open()) return const HaleyTurnResult("I couldn't open the Sentry photos.");
    HaleyPhotoSearch.clearTable?.call();
    await show(shown);
    final rest = all.length > shown.length ? ' There are ${all.length} in all.' : '';
    return HaleyTurnResult(shown.length == 1
        ? 'Here is the newest one, ${shown.single.label}.$rest'
        : 'Here are the newest ${shown.length} Sentry photos.$rest');
  }

  bool wants(String text) {
    if (parse(text) != null) return true;
    final t = _askWords(text);
    if (_namedSounds.hasMatch(t)) return true;
    if (HaleyMediaControl.likedSongs(t)) return false;
    if (RegExp(r'\bnotes?\b').hasMatch(t) && !RegExp(r'\b(?:picture|image|photo|sound|song|music|recording|video|document|spreadsheet)s?\b').hasMatch(t)) return false;
    if (_manageFor(t) != null) return true;
    final m = _actOn.firstMatch(t);
    if (m == null) return false;
    final rest = m.group(2)!;
    final kindNamed = OutputKind.values.any((k) => k != OutputKind.steps && k.words.any((w) => RegExp('\\b${RegExp.escape(w)}\\b').hasMatch(rest)));
    final back = lastListed.isNotEmpty && (_number.hasMatch(rest) || RegExp(r"^(?:it|that|that one|this one|the last one|it again)$").hasMatch(rest));
    return (kindNamed && RegExp(r"\b(?:last|latest|newest|recent|i made|you made|we made|i generated|you generated|i recorded|about|called|named|titled|number|first|second|third|fourth|fifth|that|this|my)\b").hasMatch(rest)) || back;
  }

  static String _norm(String text) => text.toLowerCase().replaceAll(RegExp(r"[^a-z0-9' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// For deciding whether a request is about what was made: "ready-made uses" (the sensor
  /// gallery) is not something Haley made. Titles are still matched on the plain words.
  static String _askWords(String text) => _norm(text).replaceAll(RegExp(r'\bready made\b'), 'readymade');

  Future<HaleyTurnResult?> answer(String text, {bool Function()? stillActive}) async {
    final t = _norm(text);
    if (HaleyMediaControl.likedSongs(t)) return null;
    final named = _namedSounds.firstMatch(t);
    if (named != null && !RegExp(r'\b(?:my|last|latest|recent|newest|that|this)\b').hasMatch(named[1]!)) {
      final sound = await _playNamedSound(named[1]!, t, () => !HaleyExperience.locked && (stillActive?.call() ?? true));
      if (sound != null) return sound;
    }
    var manage = _manageFor(t);
    if (manage != null) {
      // The new name as said, with its capitals ("Fox in snow").
      final to = manage.to;
      final said = text.trim().replaceFirst(RegExp(r'[.!?]+$'), '');
      if (to != null && said.toLowerCase().endsWith(to)) manage = (verb: manage.verb, rest: manage.rest, to: said.substring(said.length - to.length));
      return _manageAnswer(manage, () => !HaleyExperience.locked && (stillActive?.call() ?? true));
    }
    final ask = parse(text);
    if (ask == null) return _actAnswer(t);
    var found = await links();
    // Songs are sounds too: "my sound files" lists both.
    if (ask.kind != null) {
      found = found.where((l) => l.kind == ask.kind || (ask.kind == OutputKind.sound && l.kind == OutputKind.song)).toList();
    }
    if (ask.day != null) found = found.where((l) => _midnight(l.at) == ask.day).toList();
    final what = ask.kind == null ? 'anything' : 'a ${ask.kind!.word}';
    final when = ask.day == null ? '' : (ask.day == _midnight(_clock()) ? ' today' : ' yesterday');
    if (found.isEmpty) {
      if (ask.kind != null && ask.day == null) return HaleyTurnResult("I haven't made any ${ask.kind!.word}s yet.");
      return HaleyTurnResult("I don't have $what in the history$when.");
    }
    if (ask.open) {
      final link = found.first;
      final shown = await (present?.call(link) ?? Future.value(false));
      return _shown(link, shown, t);
    }
    if (ask.kind == null && ask.day == null && await (presentAll?.call() ?? Future.value(false))) {
      return HaleyTurnResult('Here is everything I have made, newest first. ${found.length} ${found.length == 1 ? 'item' : 'items'}.');
    }
    // Only the rows actually spoken, so "number 6" never means one the owner did not hear.
    _lastListed = found.take(found.length == 1 ? 1 : 5).toList();
    _listedAt = _clock();
    final names = found.take(5).map((l) => l.title).join(', ');
    final more = found.length > 5 ? ', and ${found.length - 5} more' : '';
    return HaleyTurnResult(
      found.length == 1
          ? 'One ${ask.kind?.word ?? 'thing'}$when: ${found.first.title}.'
          : '${found.length} ${ask.kind == null ? 'things' : '${ask.kind!.word}s'}$when. The newest are $names$more.',
      display: found.take(20).map((l) => '${l.kind.word}: ${l.title}').join('\n'),
    );
  }

  // ------------------------------------------------------------------ sources

  static OutputSource _catalog(String source, String channel, OutputKind kind) {
    return () async {
      Object? list;
      try {
        list = await MethodChannel(channel).invokeMethod<Object?>('list');
      } on PlatformException {
        return const [];
      } on MissingPluginException {
        return const [];
      }
      if (list is! List) return const [];
      return [
        for (final e in list.whereType<Map>())
          if (e['createdAt'] is num)
            OutputLink(
              id: '$source:${e['id']}',
              kind: kind == OutputKind.sound && '${e['label'] ?? ''}'.toLowerCase().contains('song') ? OutputKind.song : kind,
              title: '${e['label'] ?? ''}'.trim().isEmpty ? 'Untitled ${kind.word}' : '${e['label']}'.trim(),
              at: DateTime.fromMillisecondsSinceEpoch((e['createdAt'] as num).toInt()),
              catalogId: e['id'],
              version: e['version'],
            ),
      ];
    };
  }

  static const _kinds = {
    LibraryKind.pictures: OutputKind.picture,
    LibraryKind.videos: OutputKind.video,
    LibraryKind.songs: OutputKind.song,
    LibraryKind.sounds: OutputKind.sound,
    LibraryKind.recordings: OutputKind.recording,
    LibraryKind.documents: OutputKind.document,
    LibraryKind.charts: OutputKind.document,
    LibraryKind.code: OutputKind.code,
    LibraryKind.workflows: OutputKind.workflow,
  };

  /// The queue cards: every run that took long enough to show one, opened again from here
  /// with its steps and results (never run again).
  static Future<List<OutputLink>> _runs() async {
    await HaleyRuns.instance.load();
    return [
      for (final r in HaleyRuns.instance.runs.where((r) => r.shown))
        OutputLink(id: 'run:${r.id}', kind: OutputKind.steps, title: r.said, at: r.createdAt, catalogId: r.id),
    ];
  }

  /// The studio's own recordings (Haley's app files, haley/studio), which the library does
  /// not hold until kept: "what recordings do I have", "play my last recording" (Dec 8).
  static Future<List<OutputLink>> _studio() async {
    if (!Platform.isAndroid) return const [];
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/haley/studio');
      if (!await dir.exists()) return const [];
      final out = <OutputLink>[];
      final titles = {for (final item in await haleyStudio.loadItems()) item.path: item.title};
      await for (final f in dir.list(followLinks: false)) {
        if (f is! File || !RegExp(r'\.(?:m4a|wav|aac|mp3|ogg)$', caseSensitive: false).hasMatch(f.path)) continue;
        final at = await f.lastModified();
        const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
        final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
        final title = 'Recording, ${months[at.month - 1]} ${at.day} at $h:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'AM' : 'PM'}';
        out.add(OutputLink(id: 'studio:${f.path}', kind: OutputKind.recording, title: titles[f.path] ?? title, at: at, path: f.path));
      }
      return out;
    } on Object {
      return const [];
    }
  }

  static Future<List<OutputLink>> _library() async {
    if (!Platform.isAndroid) return const [];
    final items = await haleyLibraryVoice.lib.items();
    return [
      for (final i in items)
        OutputLink(
          id: 'library:${i.file.path}',
          kind: _kinds[i.kind]!,
          title: i.title,
          at: DateTime.tryParse('${i.meta['made']}') ?? i.modified,
          path: i.file.path,
          copyOf: '${i.meta['id'] ?? ''}',
        ),
    ];
  }
}
