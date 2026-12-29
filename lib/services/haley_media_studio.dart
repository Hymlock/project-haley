// Haley's audio and video studio, run by voice from anywhere ("Haley,
// start recording", "trim it to the first 30 seconds", "find and load This
// Must Be Love by Phil Collins into the studio"). Results show in the studio
// panel over whatever is on screen (lib/widgets/haley_studio_panel.dart),
// the same in-activity panel pattern as the wake image panel.
//
// Built from existing packages (owner approved Dec 6, 2026): record (capture),
// media_kit (one player for audio and video), audio_waveforms (waveform),
// ffmpeg_kit_flutter_new (edits). Files live in Haley's private studio folder;
// songs and videos from the phone are copied in first, so edits never touch
// the originals, and every edit writes a new file. Delete moves to the studio
// trash and can be undone. Each reply is based on what the tool reported.
import 'haley_filing.dart';
import 'haley_volume.dart';
import 'haley_name_match.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;

import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_media_finder.dart';
import 'haley_studio_edits.dart';
import 'haley_undo.dart';

/// The platform side of the studio, faked in tests (see haley_media_studio_engine.dart).
abstract interface class StudioEngine {
  Future<Directory> folder();
  Future<bool> startRecording(String path);
  Future<String?> stopRecording();
  Future<bool> runFfmpeg(List<String> args);
  Future<double?> durationOf(String path);
  Future<Map<Object?, Object?>> librarySearch(List<String> words, String kind);
  Future<Map<Object?, Object?>> libraryImport(String uri, String dest);
}

abstract interface class CancellableStudioEngine {
  Future<void> cancelOutput(String output);
}

/// The studio's player, faked in tests (media_kit in the app).
abstract interface class StudioPlayer {
  Future<void> open(String path, {bool play = true});
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Duration get position;
  Duration get duration;
  bool get playing;
  String? get current;
}

class StudioItem {
  StudioItem({required this.path, required this.title, required this.origin, required this.created, this.parent});
  final String path;
  String title;
  final String origin; // recording, library, edit, generated
  final DateTime created;
  final String? parent;

  bool get isVideo => HaleyStudioEdits.isVideo(path);
  String get file => path.split(Platform.pathSeparator).last.split('/').last;

  Map<String, Object?> toJson() => {'path': path, 'title': title, 'origin': origin, 'created': created.toIso8601String(), 'parent': parent};
  static StudioItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final p = j['path'], t = j['title'], o = j['origin'], c = DateTime.tryParse('${j['created']}');
    if (p is! String || t is! String || o is! String || c == null) return null;
    return StudioItem(path: p, title: t, origin: o, created: c, parent: j['parent'] as String?);
  }
}

/// What the panel shows: the list, or one item (with the player).
class StudioView {
  const StudioView(this.item, {this.recording = false, this.choices = const [], this.fullScreen = false});
  final StudioItem? item;
  final bool recording, fullScreen;
  final List<MediaCandidate> choices;
}

/// One parsed studio request.
class StudioAsk {
  const StudioAsk(this.action, {this.a, this.b, this.text, this.n, this.target = 'current', this.wanted, this.itemPath});
  final String action;
  final double? a; // seconds or a factor
  final double? b;
  final String? text; // format, new name
  final int? n;
  final String target; // current, last_recording, recording_n, last_two
  final MediaWanted? wanted;
  final String? itemPath;

  @override
  String toString() => 'StudioAsk($action, a: $a, b: $b, text: $text, n: $n, target: $target, wanted: $wanted)';
}

class HaleyMediaStudio {
  HaleyMediaStudio({required StudioEngine engine, required StudioPlayer player, DateTime Function()? clock, this.generatedList, this.generatedBytes})
      : _engine = engine, // ignore: prefer_initializing_formals
        _player = player, // ignore: prefer_initializing_formals
        _clock = clock ?? DateTime.now;

  final StudioEngine _engine;
  final StudioPlayer _player;
  final DateTime Function() _clock;
  final Future<List<Map<Object?, Object?>>> Function()? generatedList;
  final Future<Uint8List?> Function(String id, String version)? generatedBytes;
  List<Map<Object?, Object?>> generated = const [];
  bool _fullScreen = false;
  bool editBusy = false, _cancelledEdit = false;
  String? _stagedOutput;
  Timer? _loop;
  bool get looping => _loop != null;

  Future<void> openEditor(String key) async {
    await _load();
    if (key == 'list') {
      _fullScreen = true;
      await run(const StudioAsk('list'));
      return;
    }
    final it = _items.where((item) => item.file == key).firstOrNull;
    if (it == null) return;
    _fullScreen = true;
    _show(item: it);
  }

  Future<bool> openGenerated(String id, String? version, {bool fullScreen = true}) async {
    await _load();
    final entries = await generatedList?.call() ?? const [];
    final row = entries.where((e) => e['id'] == id && (version == null || e['version'] == version)).firstOrNull;
    final savedVersion = row?['version'];
    if (row == null || savedVersion is! String) return false;
    final ref = 'generated:$id:$savedVersion';
    final existing = _items.where((i) => i.parent == ref).firstOrNull;
    if (existing != null) {
      _fullScreen = fullScreen;
      _show(item: existing);
      return true;
    }
    final body = await generatedBytes?.call(id, savedVersion);
    if (body == null || body.isEmpty) return false;
    final label = row['label'] is String ? row['label'] as String : 'Generated audio';
    final file = File(await _newPath(label, 'wav'));
    try {
      await file.writeAsBytes(body, flush: true);
      final it = StudioItem(path: file.path, title: label, origin: 'generated', created: _clock(), parent: ref);
      _items.add(it);
      await _save();
      _fullScreen = fullScreen;
      _show(item: it);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  bool _openingShared = false;

  /// Opens an explicit private Studio copy from Haley's share inbox. The
  /// caller obtains the path by inbox ID, not from the sender's display name.
  /// Never auto-play or point the editor at the inbox original.
  Future<bool> openSharedCopy({
    required String id,
    required String path,
    required String title,
    required bool video,
    required bool Function() active,
  }) async {
    if (_openingShared || recording || editBusy || !active() ||
        !RegExp(r'^[a-f0-9]{12}$').hasMatch(id) || !File(path).isAbsolute) return false;
    _openingShared = true;
    File? staged;
    StudioItem? added;
    try {
      await _load();
      final source = File(path);
      final size = await source.length();
      if (size <= 0 || size > 64 * 1024 * 1024 || !active()) return false;
      final handle = await source.open();
      final List<int> header;
      try {
        header = await handle.read(16);
      } finally {
        await handle.close();
      }
      final ext = sharedContainer(header, video: video);
      if (ext == null || !active()) return false;
      final ref = 'shared:$id';
      final existing = _items.where((i) => i.parent == ref).firstOrNull;
      if (existing != null) {
        await _player.pause();
        if (!active()) return false;
        _fullScreen = true;
        _choices = const [];
        _show(item: existing);
        return true;
      }
      final dest = File(await _newPath('Shared $id', ext));
      await dest.create(exclusive: true);
      staged = dest;
      await source.copy(dest.path);
      if (await dest.length() != size || !active()) return false;
      await _player.pause();
      if (!active()) return false;
      final it = StudioItem(path: dest.path, title: title, origin: 'shared',
          created: _clock(), parent: ref);
      _items.add(it);
      added = it;
      await _save();
      // The owner chose Open in Studio; after publishing, the copy belongs to Studio even if the list closed.
      staged = null;
      added = null;
      if (!active()) return false;
      _fullScreen = true;
      _choices = const [];
      _show(item: it);
      return true;
    } on Object {
      return false;
    } finally {
      if (added != null) _items.remove(added);
      if (staged != null) {
        try { await staged.delete(); } on FileSystemException { /* already gone */ }
      }
      _openingShared = false;
    }
  }

  /// Local binary container admission, not the sender-controlled name or
  /// MIME alone. In particular plain-text playlists never reach the player.
  @visibleForTesting
  static String? sharedContainer(List<int> h, {required bool video}) {
    bool tag(int at, String s) {
      if (h.length < at + s.length) return false;
      for (var i = 0; i < s.length; i++) {
        if (h[at + i] != s.codeUnitAt(i)) return false;
      }
      return true;
    }

    final iso = tag(4, 'ftyp');
    final matroska = h.length >= 4 && h[0] == 0x1a && h[1] == 0x45 && h[2] == 0xdf && h[3] == 0xa3;
    if (video) {
      if (iso) return 'mp4';
      if (matroska) return 'mkv';
      if (tag(0, 'RIFF') && tag(8, 'AVI ')) return 'avi';
      return null;
    }
    if (tag(0, 'RIFF') && tag(8, 'WAVE')) return 'wav';
    if (tag(0, 'fLaC')) return 'flac';
    if (tag(0, 'OggS')) return 'ogg';
    if (iso) return 'm4a';
    if (tag(0, 'ID3') ||
        (h.length >= 2 && h[0] == 0xff && h[1] & 0xe0 == 0xe0)) return 'mp3';
    return null;
  }

  /// What the studio panel shows; null hides it.
  final presentation = ValueNotifier<StudioView?>(null);

  final List<StudioItem> _items = [];
  StudioItem? _current;
  String? _recordingPath;
  List<MediaCandidate> _choices = const [];
  StudioItem? _lastDeleted;
  String? _lastDeletedFrom;
  bool _loaded = false;
  StudioItem? _deleteOffer, _redoItem;
  DateTime? _deleteUntil;
  String? _deleteTicket;
  int _offerSerial = 0;

  StudioItem? get deleteOffer =>
      _deleteUntil?.isAfter(_clock()) == true ? _deleteOffer : null;

  List<StudioItem> get items => List.unmodifiable(_items);

  /// Everything in the studio, oldest first, after loading the saved list (for recording notes).
  Future<List<StudioItem>> loadItems() async {
    await _load();
    return items;
  }
  /// Output history can also see recordings made before the index existed.
  /// Change the title in the same index as Studio. Never move the audio file:
  /// players, edits and the undo stack all refer to its original path.
  Future<bool> renameRecording(String path, String title) async {
    final file = File(path);
    if (file.parent.absolute.path != (await _engine.folder()).absolute.path ||
        await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) {
      return false;
    }
    await _load();
    final old = _items.where((item) => item.path == path).firstOrNull;
    final previous = old?.title;
    final item = old ?? StudioItem(path: path, title: title, origin: 'recording', created: await file.lastModified());
    if (old == null) _items.add(item);
    item.title = title;
    _renamed.add(path);
    try {
      await _save();
      return true;
    } on Object {
      if (old == null) {
        _items.remove(item);
      } else {
        old.title = previous!;
      }
      rethrow;
    } finally {
      _renamed.remove(path);
    }
  }

  StudioItem? get current => _current;
  bool get recording => _recordingPath != null;
  bool _stopping = false;
  StudioPlayer get player => _player;

  void dismiss() {
    _deleteOffer = null;
    _fullScreen = false;
    _endLoop();
    presentation.value = null;
  }

  /// Touch: open one item in the panel (voice "it" then means this item).
  void select(StudioItem item) => _show(item: item);

  /// Touch: show the list, keeping the current item for voice.
  void showList() => presentation.value = StudioView(null, recording: recording, fullScreen: _fullScreen);

  void _show({StudioItem? item}) {
    if (item != null && !identical(item, _current)) {
      _endLoop();
      _current = item;
    }
    presentation.value = StudioView(item ?? _current, recording: recording, choices: _choices, fullScreen: _fullScreen);
  }

  // ---- storage ---------------------------------------------------------------

  Future<File> _index() async => File('${(await _engine.folder()).path}/index.json');

  final _renamed = <String>{};

  Future<void> _load() async {
    if (_loaded) _items.removeWhere((item) => !File(item.path).existsSync());
    _loaded = true;
    try {
      final f = await _index();
      if (await f.exists()) {
        final list = jsonDecode(await f.readAsString());
        if (list is List) {
          for (final j in list) {
            final it = StudioItem.fromJson(j);
            if (it == null || !File(it.path).existsSync()) continue;
            final known = _items.where((o) => o.path == it.path).firstOrNull;
            // Haley's other engine may have renamed it since: only a name given here and not saved yet wins.
            if (known == null) {
              _items.add(it);
            } else if (!_renamed.contains(it.path)) {
              known.title = it.title;
            }
          }
        }
      }
    } on Object {
      // A damaged index starts empty; the files stay on disk.
    }
  }

  Future<void> _save() async {
    const lock = MethodChannel('haley/queue_locks');
    const name = 'studio-index';
    String? token;
    if (Platform.isAndroid) {
      final clock = Stopwatch()..start();
      while ((token = await lock.invokeMethod<String>('acquire', {'name': name})) == null) {
        if (clock.elapsed >= const Duration(seconds: 4)) throw StateError('Studio index is busy.');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    try {
      final f = await _index();
      await _load(); // Merge other engine's published copies under the same Android transaction lock.
      final pending = File('${f.path}.${_clock().microsecondsSinceEpoch}.${identityHashCode(this)}.tmp');
      await pending.writeAsString(jsonEncode([for (final i in _items) i.toJson()]), flush: true);
      await pending.rename(f.path);
    } finally {
      if (token != null) await lock.invokeMethod<bool>('release', {'name': name, 'token': token});
    }
    HaleyFiling.made();
  }

  Future<String> _newPath(String base, String ext) async {
    final dir = (await _engine.folder()).path;
    final stamp = _clock().toIso8601String().replaceAll(RegExp(r'[^0-9]'), '').substring(0, 14);
    final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim().replaceAll(' ', '_');
    var p = '$dir/${safe.isEmpty ? 'item' : safe}_$stamp.$ext';
    var i = 2;
    while (File(p).existsSync()) {
      p = '$dir/${safe}_${stamp}_${i++}.$ext';
    }
    return p;
  }

  List<StudioItem> get _recordings => [for (final i in _items) if (i.origin == 'recording') i];

  // ---- recognising -------------------------------------------------------------

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[?!,]+'), '')
      .replaceAll(RegExp(r'\.$'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(RegExp(r'^(?:please|can you|could you|would you)\s+'), '')
      .replaceFirst(RegExp(r'\s+please$'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static const _numWords = {
    'zero': 0, 'a': 1, 'an': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8,
    'nine': 9, 'ten': 10, 'fifteen': 15, 'twenty': 20, 'thirty': 30, 'forty': 40, 'forty five': 45, 'fifty': 50, 'sixty': 60, 'ninety': 90,
    'first': 1, 'second': 2, 'third': 3, 'fourth': 4, 'fifth': 5,
  };

  static const _time = r'((?:\d+:\d{1,2})|(?:\d+(?:\.\d+)?|[a-z]+(?: [a-z]+)?) ?(?:seconds?|secs?|s|minutes?|mins?|m)?)';

  /// "1:30", "90 seconds", "two minutes", "10" -> seconds.
  static final _madeNoun = RegExp(r'\b(?:(?:the|my|that|this) (?:(?:last|latest|newest|new|generated|made|first|second|third) )?(?:sound|sounds|chime|bell|tone|ding|beep|jingle|sound effect)|(?:first|second|third|fourth|fifth|\d+) (?:generated |made )?(?:sound|song|audio))\b');
  static final _madeEdit = RegExp(r'^(?:trim|cut|keep|remove|delete the (?:first|last)|fade|normali[sz]e|make|turn|loop|speed|slow|reverse|boost)\b');

  /// Loose edit wording said the way people say it, put in the studio's own phrasing: "half a
  /// second", "keep only the part between 1.5 and 4 seconds", "remove the pause from two to
  /// four seconds", "fade the last half-second out", "cut the first second off the bell",
  /// "undo that audio trim", and a trailing "but keep the original" (the studio always keeps it).
  static String loosen(String said, {bool active = false}) {
    var t = said
        .replaceAll(RegExp(r'\bhalf(?: a | |-)second\b'), '0.5 seconds')
        .replaceFirst(RegExp(r' (?:but|and) (?:keep the original|dont (?:export|save)(?: it)?(?: yet)?|let me hear it(?: first| before you save(?: it)?)?)$'), '')
        .replaceFirst(RegExp(r' without (?:saving|exporting)(?: it)?$'), '');
    if (active) {
      t = t.replaceAll(RegExp(r'\b(?:this|that|the|my)(?: (?:new|generated|made))? (?:sound|chime|bell|tone|ding|beep|jingle|sound effect|clip)\b'), 'it');
    }
    t = t.replaceAllMapped(RegExp(r'\b(?:this|that) (clip|recording|track|song|video|audio)\b'), (m) => 'the ${m[1]}');
    t = t.replaceFirstMapped(RegExp(r'^(trim|keep)(?: only)?(?: (?:the|this) (?:part|bit|section))? (?:between|from) (.+?) (?:and|to) '),
        (m) => '${m[1] == 'keep' ? 'keep' : 'trim'} from ${m[2]} to ');
    t = t.replaceFirstMapped(RegExp(r'^(cut|remove|delete)(?: out)? the (?:pause|silence|gap|bit|part|section)(?: in the middle)? (?:between|from) (.+?) (?:and|to) '),
        (m) => '${m[1]} from ${m[2]} to ');
    t = t.replaceFirst(RegExp(r' off (?=it$|that$|this$|the |my )'), ' from ');
    // Only a fade in at the start or a fade out at the end, as the studio does them; "fade out
    // the first second" is left alone, never turned into a tail fade.
    t = t.replaceFirstMapped(RegExp(r'^fade (?:it |that |this )?(?:(in) (?:over|for) the first|(out) (?:over|for) the last) '), (m) => 'fade ${m[1] ?? m[2]} for ');
    t = t.replaceFirstMapped(RegExp(r'^fade the (?:last (.+?) out|first (.+?) in)$'), (m) => m[1] != null ? 'fade out for ${m[1]}' : 'fade in for ${m[2]}');
    return t.replaceFirstMapped(RegExp(r'^(undo|redo) (?:that|the|the last|my last)(?: audio)? (?:trim|fade|cut|edit|change)$'), (m) => m[1]!);
  }

  static double? seconds(String s) {
    final t = s.trim();
    final clock = RegExp(r'^(\d+):(\d{1,2})$').firstMatch(t);
    if (clock != null) return int.parse(clock.group(1)!) * 60.0 + int.parse(clock.group(2)!);
    final m = RegExp(r'^(\d+(?:\.\d+)?|[a-z]+(?: [a-z]+)??) ?(seconds?|secs?|s|minutes?|mins?|m)?$').firstMatch(t);
    if (m == null) return null;
    final v = double.tryParse(m.group(1)!) ?? _numWords[m.group(1)!]?.toDouble();
    if (v == null) return null;
    final unit = m.group(2) ?? 's';
    return unit.startsWith('m') ? v * 60 : v;
  }

  static int? _n(String s) => int.tryParse(s) ?? _numWords[s];

  static const _it = r'(?:it|that|this|the (?:recording|clip|song|track|video|file|audio)|the last recording|my last recording)';

  static String _target(String t) {
    if (RegExp(r'\b(?:last|latest|newest) recording\b').hasMatch(t)) return 'last_recording';
    if (RegExp(r'\brecording (?:number )?\d+\b').hasMatch(t)) return 'recording_n';
    return 'current';
  }

  static int? _recordingN(String t) {
    final m = RegExp(r'\brecording (?:number )?(\d+)\b').firstMatch(t);
    return m == null ? null : int.parse(m.group(1)!);
  }

  /// Parses a studio request. [active] is true while the studio has something open or
  /// playing, which lets short phrases ("pause", "skip ahead 10 seconds") reach it.
  static StudioAsk? parse(String text, {bool active = false, bool choosing = false}) {
    final said = _clean(text);
    if (said.isEmpty || said.length > 200) return null;
    // "Turn it up" and "turn the sound off" are the phone's volume. A clip is changed when it is
    // named, or told to be louder while it is open.
    if (HaleyVolume.parse(said) != null && !(active && RegExp(r'^(?:make|boost) ').hasMatch(said))) return null;
    // A made sound named loosely ("the bell", "the latest sound") with nothing open: it is not
    // guessed (exact item only); the owner opens it first.
    final nth = RegExp(r'^(?:edit|open) (?:the )?(first|second|third|fourth|fifth|\d+)(?: generated| made)? (?:sound|song|audio)\b').firstMatch(said);
    if (nth != null) return StudioAsk('edit_last', n: _n(nth.group(1)!));
    // With a clip open, "my last sound" may be another item than the open one: asked to open it
    // too, never applied to the open clip.
    if (_madeEdit.hasMatch(said) && _madeNoun.hasMatch(said) &&
        (!active || RegExp(r'\b(?:last|latest|newest|first|second|third) (?:generated |made )?(?:sound|song|audio|chime|bell|tone)\b').hasMatch(said))) {
      return const StudioAsk('open_first');
    }
    final t = loosen(said, active: active);
    bool m(String p) => RegExp('^(?:$p)\$').hasMatch(t);
    final target = _target(t);
    final rn = _recordingN(t);
    StudioAsk ask(String action, {double? a, double? b, String? text, int? n}) =>
        StudioAsk(action, a: a, b: b, text: text, n: n ?? rn, target: target);

    // Picking between matches after "which one?".
    if (choosing) {
      final pick = RegExp(r'^(?:(?:play |load |open )?(?:the |number )?(\d+|first|second|third|fourth|fifth)(?: one)?|the one by (.+))$').firstMatch(t);
      if (pick != null) {
        return pick.group(2) != null ? StudioAsk('choose', text: pick.group(2)) : StudioAsk('choose', n: _n(pick.group(1)!));
      }
    }
    final decision = RegExp(r'^(confirm delete recording|keep the recording|cancel delete recording)(?: ([0-9]+-[0-9]+))?$').firstMatch(t);
    if (decision != null) {
      return StudioAsk(decision.group(1) == 'confirm delete recording' ? 'approve_delete' : 'deny_delete', text: decision.group(2));
    }
    // Recording.
    if (m('(?:start|begin) (?:a )?(?:new )?(?:voice )?recording(?: audio)?|record (?:audio|a voice memo|a memo|this|me|my voice|a recording)|start recording (?:audio|me|this)|take a voice memo|new recording')) {
      return const StudioAsk('record');
    }
    if (m('stop (?:the |my |this )?recording|(?:end|finish) (?:the |my |this )?recording|stop recording (?:now|audio)|thats enough recording')) return const StudioAsk('stop_recording');
    // A recording can't be paused or thrown away while it runs: she says so, and it keeps going.
    final hold = RegExp(r'^(pause|resume|unpause|continue|cancel|discard) (?:the |my |this )?recording(?: now)?$').firstMatch(t);
    if (hold != null) return StudioAsk('recording_hold', text: hold.group(1));
    // List and open.
    if (m('(?:show|open|pull up|bring up|list) (?:me )?(?:my|the) (?:recordings|voice memos|studio(?: files)?|audio studio|video studio|media studio)|open (?:the )?(?:audio |video |media )?studio|(?:what|which) recordings do i have')) {
      return const StudioAsk('list');
    }
    if (m('(?:close|hide) (?:the )?(?:audio |video |media )?studio')) return const StudioAsk('close');
    // Delete, restore, undo.
    if (m('(?:delete|remove|trash|get rid of|throw away) (?:that|this|it|(?:the|that|my) (?:last|latest) recording|recording (?:number )?\\d+|(?:this|that) (?:recording|clip|file|track|video|song))(?: from the studio)?')) {
      return ask('delete');
    }
    if (m('(?:undo (?:the )?delete|bring (?:that |it |the recording )?back|restore (?:the |that )?(?:last )?(?:deleted )?(?:recording|file|clip|it|that))')) return const StudioAsk('restore');
    if (m('undo (?:that|the last edit|it)|undo')) return active ? const StudioAsk('undo') : null;
    if (m('cancel (?:the )?audio edit|stop (?:the )?audio export')) return const StudioAsk('cancel_edit');
    if (m('redo (?:that|the last edit|it)|redo')) return active ? const StudioAsk('redo') : null;
    if (m('(?:open|edit) (?:the |my )?(?:last|latest) (?:generated )?(?:audio|sound)(?: in the (?:studio|editor|audio editor))?')) return const StudioAsk('edit_last');
    if (m('(?:open|edit) (?:the )?(?:last|latest) (?:generated )?(?:sound|song)(?: in the (?:studio|editor))?')) return const StudioAsk('pick_generated');
    if (m('stop looping|turn off (?:the )?loop')) return active ? const StudioAsk('stop_loop') : null;
    final loop = RegExp('^(?:loop|repeat)(?: $_it)? (?:from )?$_time (?:to|until|through) $_time\$').firstMatch(t);
    if (loop != null) {
      final a = seconds(loop.group(1)!), b = seconds(loop.group(2)!);
      if (a != null && b != null && b > a) return ask('loop', a: a, b: b);
    }
    final gain = RegExp(r'^(?:set|change|adjust) (?:the )?gain(?: to| by)? ([+-]?\d+(?:\.\d+)?) (?:db|decibels?)$').firstMatch(t);
    if (gain != null) return ask('gain', a: double.tryParse(gain.group(1)!));
    // Find and load from the phone ("find and load This Must Be Love by Phil Collins into our audio studio").
    final load = RegExp(r'^(?:find (?:and )?(?:load|open|bring|put|import)|find|load|open|bring|put|import|get) (?:the (?:song|video|track) )?(.+?)(?: (?:and )?(?:load|open|put|bring) it)? (?:into|in|to|on) (?:our|the|my) (?:audio |video |media |sound )?studio$').firstMatch(t);
    if (load != null) {
      final w = _wanted(load.group(1)!);
      if (w != null) return StudioAsk('load', wanted: w);
    }
    final playVideo = RegExp(r'^(?:play|watch|show me|open) (?:the |my )?video (?:of |called |named )?(.+)$').firstMatch(t);
    if (playVideo != null) {
      final w = _wanted(playVideo.group(1)!, kind: 'video');
      if (w != null) return StudioAsk('load', wanted: w, text: 'play');
    }
    // Playback of studio items.
    if (m('play (?:my |the )?(?:last|latest|newest) recording|play recording (?:number )?\\d+|play (?:it|that|this) (?:back|again)|play (?:it|that) in the studio')) {
      return ask('play');
    }
    if (active) {
      if (m('pause|pause (?:it|that|playback|the recording|the video|the studio)|stop (?:it|playing|playback)')) return const StudioAsk('pause');
      if (m('play|resume|continue|keep playing|play it')) return const StudioAsk('resume');
      final go = RegExp('^(?:go|jump|skip|seek)(?: to)? $_time\$').firstMatch(t);
      if (go != null && t.contains(' to ')) {
        final s = seconds(go.group(1)!);
        if (s != null) return StudioAsk('seek_to', a: s);
      }
      final fwd = RegExp('^(?:skip|jump|go|fast forward)(?: ahead| forward)? $_time(?: ahead| forward)?\$').firstMatch(t);
      if (fwd != null && !t.contains(' to ')) {
        final s = seconds(fwd.group(1)!);
        if (s != null) return StudioAsk('seek_by', a: s);
      }
      final back = RegExp('^(?:go back|rewind|back|skip back|jump back) $_time\$').firstMatch(t);
      if (back != null) {
        final s = seconds(back.group(1)!);
        if (s != null) return StudioAsk('seek_by', a: -s);
      }
      if (m('(?:start over|from the (?:beginning|top)|restart it|play it from the start)')) return const StudioAsk('seek_to', a: 0);
    }
    // Edits. "it" means what the studio has open, else the last recording.
    final keepFirst = RegExp('^(?:trim|cut|shorten) $_it to (?:the )?first $_time\$|^keep (?:only )?(?:the )?first $_time(?: of $_it)?\$').firstMatch(t);
    if (keepFirst != null) {
      final s = seconds(keepFirst.group(1) ?? keepFirst.group(2)!);
      if (s != null) return ask('trim', a: 0, b: s);
    }
    final keepLast = RegExp('^(?:trim|cut|shorten) $_it to (?:the )?last $_time\$|^keep (?:only )?(?:the )?last $_time(?: of $_it)?\$').firstMatch(t);
    if (keepLast != null) {
      final s = seconds(keepLast.group(1) ?? keepLast.group(2)!);
      if (s != null) return ask('trim_last', a: s);
    }
    final keepRange = RegExp('^(?:trim|keep)(?: $_it)? (?:from )?$_time (?:to|until|through) $_time\$').firstMatch(t);
    if (keepRange != null) {
      final a = seconds(keepRange.group(1)!), b = seconds(keepRange.group(2)!);
      if (a != null && b != null && b > a) return ask('trim', a: a, b: b);
    }
    final cutRange = RegExp('^(?:cut|remove|delete) (?:out )?(?:the part )?(?:from )?$_time (?:to|until|through) $_time(?: (?:of|from) $_it)?\$').firstMatch(t);
    if (cutRange != null) {
      final a = seconds(cutRange.group(1)!), b = seconds(cutRange.group(2)!);
      if (a != null && b != null && b > a) return ask('cut', a: a, b: b);
    }
    final cutFirst = RegExp('^(?:cut|remove|delete|trim) (?:off )?(?:the )?first $_time(?: (?:of|from) $_it)?\$').firstMatch(t);
    if (cutFirst != null) {
      final s = seconds(cutFirst.group(1)!);
      if (s != null) return ask('cut_first', a: s);
    }
    final cutLast = RegExp('^(?:cut|remove|delete|trim) (?:off )?(?:the )?last $_time(?: (?:of|from) $_it)?\$').firstMatch(t);
    if (cutLast != null) {
      final s = seconds(cutLast.group(1)!);
      if (s != null) return ask('cut_last', a: s);
    }
    final fade = RegExp('^(?:add a |make a |do a )?fade (in|out)(?: $_it)?(?: (?:over|for) $_time)?\$|^fade $_it (in|out)(?: (?:over|for) $_time)?\$').firstMatch(t);
    if (fade != null) {
      final dir = fade.group(1) ?? fade.group(3)!;
      final len = seconds(fade.group(2) ?? fade.group(4) ?? '3') ?? 3;
      return ask(dir == 'in' ? 'fade_in' : 'fade_out', a: len);
    }
    if (m('normali[sz]e(?: $_it)?|even out the (?:volume|sound|levels)(?: of $_it)?|level (?:it|the volume) out')) return ask('normalize');
    if (m('make $_it louder|boost (?:the volume of )?$_it|turn $_it up')) return ask('louder');
    if (m('make $_it (?:quieter|softer)|turn $_it down')) return ask('quieter');
    if (m('speed $_it up|make $_it faster|play $_it faster')) return ask('speed', a: 1.25);
    if (m('slow $_it down|make $_it slower')) return ask('speed', a: 0.8);
    final half = RegExp('^(?:make $_it |change $_it to )?(half|double|twice|normal) speed\$').firstMatch(t);
    if (half != null) return ask('speed', a: switch (half.group(1)) { 'half' => 0.5, 'double' || 'twice' => 2.0, _ => 1.0 });
    if (m('reverse $_it|play $_it backwards|make $_it play backwards')) return ask('reverse');
    final conv = RegExp('^(?:convert|change|turn|save|export|make)(?: $_it)? (?:to|into|as)(?: an?)? (mp3|wav|m4a|aac|flac|ogg|opus|mp4|mov|mkv|webm)(?: file)?\$').firstMatch(t);
    if (conv != null) return ask('convert', text: conv.group(1));
    if (m('(?:extract|pull|get|rip|save) (?:the )?(?:audio|sound|soundtrack|music)(?: track)? (?:from|out of|of) (?:it|that|this|the video|this video|that video)|extract (?:the )?audio')) {
      return ask('extract_audio');
    }
    final join = RegExp(r'^(?:join|combine|merge|put together) (?:the )?(?:last (two|three|2|3) recordings|recordings? (?:number )?(\d+) and (\d+))$').firstMatch(t);
    if (join != null) {
      if (join.group(1) != null) return StudioAsk('join', n: _n(join.group(1)!), target: 'last_n');
      return StudioAsk('join', a: double.parse(join.group(2)!), b: double.parse(join.group(3)!), target: 'pair');
    }
    final rename = RegExp('^(?:rename|call|name) $_it (?:to |as )?(.{1,60})\$').firstMatch(t);
    if (rename != null) return ask('rename', text: rename.group(1)!.trim());
    return null;
  }

  static MediaWanted? _wanted(String phrase, {String kind = 'any'}) {
    var p = phrase.trim().replaceFirst(RegExp(r'^(?:the song|the track|the video|song|track|my)\s+'), '');
    if (p.isEmpty) return null;
    var k = kind;
    if (RegExp(r'\b(?:video|movie|clip)\b').hasMatch(p) && kind == 'any') k = 'video';
    final by = RegExp(r'^(.+?) by (.+)$').firstMatch(p);
    if (by != null) return MediaWanted(by.group(1)!.trim(), artist: by.group(2)!.trim(), kind: k);
    return MediaWanted(p, kind: k);
  }

  bool get _active => _current != null && (presentation.value != null || _player.playing);

  bool wants(String text) => parse(text, active: _active, choosing: _choices.isNotEmpty) != null;

  Future<HaleyTurnResult?> answer(String text) async {
    final ask = parse(text, active: _active, choosing: _choices.isNotEmpty);
    if (ask == null) return null;
    final spoken = await run(ask);
    final view = presentation.value;
    if (view == null) return HaleyTurnResult(spoken);
    final presented = view.item;
    final offer = deleteOffer;
    return HaleyTurnResult(spoken, result: {
      'kind': 'studio',
      'id': presented?.file ?? 'list',
      'title': presented?.title ?? 'Audio studio',
      if (offer != null && ask.action == 'delete') 'approval': _deleteTicket,
      if (view.recording) 'recording': true,
      if (view.item == null)
        'items': [for (final it in items.reversed.take(6)) it.title,
          for (final it in generated.take(6)) if (it['label'] is String) it['label']],
    });
  }

  // ---- doing -----------------------------------------------------------------

  Future<String> run(StudioAsk ask) async {
    await _load();
    if (ask.action != 'choose') _choices = const [];
    switch (ask.action) {
      case 'record':
        return _record();
      case 'stop_recording':
        return _stopRecording();
      case 'recording_hold':
        // "Pause the recording" while a saved one plays is the player's pause.
        if (_recordingPath == null && _active && ask.text == 'pause') return run(const StudioAsk('pause'));
        if (_recordingPath == null && _active && ask.text != 'cancel' && ask.text != 'discard') return run(const StudioAsk('resume'));
        return _recordingPath == null
            ? 'I am not recording.'
            : 'I can\'t pause or cancel a recording. It is still recording. Say "stop recording" to save it; you can delete it after.';
      case 'list':
        generated = await generatedList?.call() ?? const [];
        showList();
        if (_items.isEmpty && generated.isEmpty) return 'The studio is open. It is empty: say "start recording", or "load" a song or video by name.';
        final recs = _recordings.length;
        final count = _items.length + generated.length;
        return 'The studio is open, with $count item${count == 1 ? '' : 's'}'
            '${recs > 0 ? ', $recs of them recording${recs == 1 ? '' : 's'}' : ''}.';
      case 'pick_generated':
        generated = await generatedList?.call() ?? const [];
        showList();
        if (generated.isEmpty) return 'There is no generated audio to edit yet.';
        return 'Sound and song type is not saved for these items. Choose the title to open in the editor.';
      case 'open_first':
        return 'Open that sound first, then tell me the edit: say "edit my last sound", or "edit the second sound", '
            'or open it from the list.';
      case 'edit_last':
        final rows = await generatedList?.call() ?? const [];
        final row = rows.length >= (ask.n ?? 1) ? rows[(ask.n ?? 1) - 1] : null;
        if (row?['id'] is! String || row?['version'] is! String) return 'There is no generated audio to edit yet.';
        return await openGenerated(row!['id'] as String, row['version'] as String, fullScreen: false)
            ? 'Opened ${_current!.title} in the audio editor.' : 'I could not open that generated audio.';
      case 'cancel_edit':
        if (!editBusy || _stagedOutput == null) return 'There is no unfinished audio edit to cancel.';
        _cancelledEdit = true;
        final engine = _engine;
        if (engine is CancellableStudioEngine) await (engine as CancellableStudioEngine).cancelOutput(_stagedOutput!);
        return 'I asked the editor to cancel the copy.';
      case 'loop':
        return _startLoop(ask);
      case 'stop_loop':
        _endLoop();
        return 'Loop turned off.';
      case 'close':
        dismiss();
        await _player.pause();
        return 'Studio closed.';
      case 'delete':
        final it = _pick(ask);
        if (it == null) return _nothing(ask);
        _deleteOffer = it;
        _deleteUntil = _clock().add(const Duration(seconds: 45));
        _deleteTicket = '${_clock().microsecondsSinceEpoch}-${++_offerSerial}';
        presentation.value = StudioView(presentation.value?.item ?? it, recording: recording, fullScreen: _fullScreen);
        return 'Move ${it.title} to the studio trash? Say confirm delete recording, or keep the recording.';
      case 'approve_delete':
        if (ask.text != null && ask.text != _deleteTicket) return 'That confirmation is no longer active.';
        final it = deleteOffer;
        _deleteOffer = null;
        if (it == null || !_items.contains(it)) return 'There is no recording deletion to approve.';
        return _delete(StudioAsk('delete', itemPath: it.path));
      case 'deny_delete':
        if (ask.text != null && ask.text != _deleteTicket) return 'That confirmation is no longer active.';
        _deleteOffer = null;
        _show();
        return 'Kept the recording unchanged.';
      case 'restore':
        return _restore();
      case 'undo':
        return _undo();
      case 'redo':
        final it = _redoItem;
        if (it == null || !await File(it.path).exists()) return 'There is no edit to redo.';
        _redoItem = null;
        _show(item: it);
        return 'Restored ${it.title} to the editor.';
      case 'load':
        return _load2(ask.wanted!, play: ask.text == 'play');
      case 'choose':
        return _choose(ask);
      case 'play':
        final it = _pick(ask);
        if (it == null) return _nothing(ask);
        await _player.open(it.path);
        _show(item: it);
        return _player.current == it.path ? 'Playing ${it.title}.' : 'The player could not open ${it.title}.';
      case 'pause':
        await _player.pause();
        return _player.playing ? 'The player did not pause.' : 'Paused.';
      case 'resume':
        await _player.play();
        return _player.playing ? 'Playing.' : 'The player did not start.';
      case 'seek_to' || 'seek_by':
        final target = ask.action == 'seek_to' ? ask.a! : _player.position.inMilliseconds / 1000 + ask.a!;
        final len = _player.duration.inMilliseconds / 1000;
        final to = target.clamp(0, len > 0 ? len : target.abs()).toDouble();
        await _player.seek(Duration(milliseconds: (to * 1000).round()));
        return 'At ${_clock2(_player.position.inMilliseconds / 1000)}.';
      case 'rename':
        final it = _pick(ask);
        if (it == null) return _nothing(ask);
        if (!await renameRecording(it.path, ask.text!)) return 'That studio file is no longer available.';
        _show(item: it);
        return 'Renamed to ${it.title}.';
      case 'join':
        return _join(ask);
      default:
        if (editBusy) return 'An audio edit is already running.';
        editBusy = true;
        _cancelledEdit = false;
        // The studio shows the edit as running at once, so Cancel edit is there for it (Dec 29:
        // the panel redrew before editBusy was set, and Cancel edit only showed after leaving).
        _show();
        try { return await _edit(ask); } finally {
          editBusy = false;
          _stagedOutput = null;
        }
    }
  }

  static String _clock2(double s) {
    final t = s.round();
    return '${t ~/ 60}:${(t % 60).toString().padLeft(2, '0')}';
  }

  StudioItem? _pick(StudioAsk ask) {
    final exact = ask.itemPath;
    if (exact != null) return _items.where((i) => i.path == exact).firstOrNull;
    switch (ask.target) {
      case 'last_recording':
        final r = _recordings;
        return r.isEmpty ? null : r.last;
      case 'recording_n':
        final r = _recordings;
        final n = ask.n;
        return n == null || n < 1 || n > r.length ? null : r[n - 1];
      default:
        return _current ?? (_recordings.isEmpty ? (_items.isEmpty ? null : _items.last) : _recordings.last);
    }
  }

  String _nothing(StudioAsk ask) => switch (ask.target) {
        'last_recording' => 'There are no recordings yet.',
        'recording_n' => 'There is no recording number ${ask.n}. You have ${_recordings.length}.',
        _ => 'Nothing is open in the studio yet.',
      };

  Future<String> _record() async {
    if (recording) return 'I am already recording.';
    // The last recording is still being saved: a new one waits, so its stop is never blocked (Dot, Dec 29).
    if (_stopping) return "I'm still saving the last recording. Ask again in a moment.";
    await _player.pause();
    final path = await _newPath('Recording', 'm4a');
    if (!await _engine.startRecording(path)) {
      return 'I could not start recording. Haley needs the microphone permission, and nothing else may be using the mic.';
    }
    _recordingPath = path;
    _show(item: null);
    return 'Recording. Say "stop recording" when you are done.';
  }

  Future<String> _stopRecording() async {
    // One stop at a time: a second ask while it saves is not a second stop (Dec 29).
    if (_stopping) return "I'm stopping the recording now.";
    final wanted = _recordingPath;
    if (wanted == null) return 'I am not recording.';
    _stopping = true;
    try {
      return await _stopAndSave(wanted);
    } finally {
      _stopping = false; // only once the save is done (Dec 29)
    }
  }

  Future<String> _stopAndSave(String wanted) async {
    final path = await _engine.stopRecording();
    // The recorder gave no file: it may still be recording, so it stays marked as recording and
    // can be stopped again (Dec 29: the state was cleared first, and a retry was lost).
    if (path == null) {
      _show();
      return 'I couldn\'t confirm the recording stopped. Say "stop recording" again, or tap Stop on Haley\'s screen.';
    }
    _recordingPath = null;
    final f = File(path);
    if (!f.existsSync() || f.lengthSync() == 0) {
      _show();
      return 'I stopped the recording, but it did not save.';
    }
    final it = StudioItem(path: f.path, title: 'Recording ${_recordings.length + 1}', origin: 'recording', created: _clock());
    _items.add(it);
    await _save();
    _show(item: it);
    final len = await _engine.durationOf(f.path);
    return 'Saved ${it.title}${len == null ? '' : ', ${_clock2(len)} long'}.';
  }

  // Dart rename replaces an existing file. A name can be reused while a
  // recording is in the trash, including by a second engine. Reserve a free
  // destination exclusively before moving either way.
  static Future<String> _moveWithoutReplacing(String from, String wanted) async {
    final dot = wanted.lastIndexOf('.');
    final split = dot > wanted.lastIndexOf('/') && dot > wanted.lastIndexOf('\\') ? dot : wanted.length;
    for (var n = 1; ; n++) {
      final path = n == 1 ? wanted : '${wanted.substring(0, split)} ($n)${wanted.substring(split)}';
      final target = File(path);
      try {
        await target.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        await File(from).rename(path);
        return path;
      } on FileSystemException {
        await target.delete();
        rethrow;
      }
    }
  }

  Future<String> _delete(StudioAsk ask) async {
    final it = _pick(ask);
    if (it == null) return _nothing(ask);
    if (_player.current == it.path) await _player.pause();
    final trash = Directory('${(await _engine.folder()).path}/.trash');
    await trash.create(recursive: true);
    final moved = await _moveWithoutReplacing(it.path, '${trash.path}/${it.file}');
    _items.remove(it);
    _lastDeleted = it;
    _lastDeletedFrom = moved;
    if (_current == it) _current = _items.isEmpty ? null : _items.last;
    await _save();
    _show();
    HaleyUndo.instance.did(() async => identical(_lastDeleted, it) ? Undone.done(await _restore()) : const Undone.gone(), kind: HaleyUndo.closed);
    return 'Moved ${it.title} to the studio trash. Say "undo delete" to bring it back.';
  }

  Future<String> _restore() async {
    final it = _lastDeleted, from = _lastDeletedFrom;
    if (it == null || from == null || !File(from).existsSync()) return 'There is nothing to bring back.';
    final path = await _moveWithoutReplacing(from, it.path);
    _items.add(path == it.path ? it : StudioItem(path: path, title: it.title,
        origin: it.origin, created: it.created, parent: it.parent));
    _lastDeleted = null;
    _lastDeletedFrom = null;
    await _save();
    _show(item: it);
    return 'Brought back ${it.title}.';
  }

  Future<String> _undo() async {
    final it = _current;
    if (it == null || it.origin != 'edit') return 'The last change cannot be undone here.';
    final parent = _items.where((i) => i.path == it.parent).firstOrNull;
    if (parent == null) return 'The source copy is no longer in the studio.';
    _redoItem = it;
    await _player.pause();
    _show(item: parent);
    return 'Showing ${parent.title}. The edit is still available to redo.';
  }

  Future<String> _load2(MediaWanted wanted, {bool play = false}) async {
    // Studio items first, by title.
    final own = HaleyMediaFinder.rank(wanted, [for (final i in _items) MediaCandidate(uri: 'studio:${i.path}', title: i.title, kind: i.isVideo ? 'video' : 'audio')]);
    if (own.length == 1) {
      final it = _items.firstWhere((i) => 'studio:${i.path}' == own.first.uri);
      if (play) await _player.open(it.path);
      _show(item: it);
      return '${it.title} is open in the studio.';
    }
    final r = await _engine.librarySearch(HaleyMediaFinder.searchWords(wanted), wanted.kind);
    if (r['status'] == 'LOCKED') return 'Unlock your phone before looking for music or videos.';
    if (r['status'] == 'NEEDS_PERMISSION') {
      return 'I need permission to look through your music and videos. Allow "Music and videos" in Set up permissions, then ask again.';
    }
    if (r['status'] != 'OK') return 'I could not search the phone\'s music and videos.';
    final all = [for (final m in (r['items'] as List?) ?? const []) MediaCandidate.fromMap(m as Map)];
    final found = HaleyMediaFinder.rank(wanted, all);
    final said = wanted.artist == null ? '"${wanted.title}"' : '"${wanted.title}" by ${wanted.artist}';
    if (found.isEmpty) {
      return 'I could not find $said in the music and videos Android makes visible to Haley (which can include Music, Download, Recordings and Movies).';
    }
    if (found.length > 1) {
      _choices = found.take(5).toList();
      _show();
      final shown = _choices;
      final list = [for (final c in shown) '${c.spoken}${c.kind == 'video' ? ' (video)' : ''}'];
      // Its own numbered list stays on the studio card; the shared question shows, says and remembers it.
      final labels = HaleyNameMatch.unique(list);
      return HaleyNameMatch.instance.choose('studio_media', said, labels, (pick) async {
        final c = shown[labels.indexOf(pick)];
        _choices = const [];
        return _import(c, play: play);
      });
    }
    return _import(found.single, play: play);
  }

  Future<String> _choose(StudioAsk ask) async {
    final options = _choices;
    MediaCandidate? c;
    if (ask.n != null && ask.n! >= 1 && ask.n! <= options.length) c = options[ask.n! - 1];
    if (ask.text != null) {
      final artist = HaleyMediaFinder.norm(ask.text!);
      final matches = options.where((o) => artist.isNotEmpty && o.artist != null &&
          HaleyMediaFinder.norm(o.artist!).contains(artist)).toList();
      if (matches.length > 1) return 'More than one has that artist. Say the number of the one you want.';
      c = matches.singleOrNull;
    }
    if (c == null) return 'That was not one of the choices. Say its number.';
    _choices = const [];
    return _import(c);
  }

  Future<String> _import(MediaCandidate c, {bool play = false}) async {
    final suffix = (c.file ?? '').contains('.') ? c.file!.split('.').last.toLowerCase() : '';
    final ext = RegExp(r'^[a-z0-9]{1,10}$').hasMatch(suffix) ? suffix : (c.kind == 'video' ? 'mp4' : 'mp3');
    final dest = await _newPath(c.name, ext);
    final r = await _engine.libraryImport(c.uri, dest);
    final path = r['path'];
    if (r['status'] == 'LOCKED') return 'Unlock your phone and look for the item again before importing it.';
    if (r['status'] == 'NEEDS_PERMISSION') return 'Allow access to that music or video, then look for it again.';
    if (r['status'] != 'OK' || path is! String || !File(path).existsSync()) return 'I found ${c.spoken}, but could not copy it into the studio. Look for it again to retry.';
    final it = StudioItem(path: path, title: c.spoken, origin: 'library', created: _clock());
    _items.add(it);
    await _save();
    if (play) {
      try { await _player.open(path); } on Object { /* The copy is still usable in Studio. */ }
    }
    _show(item: it);
    final playback = !play ? '' :
        _player.current == path && _player.playing ? ' Playback started.' : ' I could not confirm playback started.';
    return 'Loaded ${c.spoken} into the studio.$playback The original stays where it was.';
  }

  Future<String> _join(StudioAsk ask) async {
    final recs = _recordings;
    final List<StudioItem> parts;
    if (ask.target == 'last_n') {
      final n = ask.n ?? 2;
      if (recs.length < n) return 'There are only ${recs.length} recordings.';
      parts = recs.sublist(recs.length - n);
    } else {
      final a = ask.a!.toInt(), b = ask.b!.toInt();
      if (a < 1 || b < 1 || a > recs.length || b > recs.length) return 'You have ${recs.length} recordings.';
      parts = [recs[a - 1], recs[b - 1]];
    }
    final out = await _newPath('Joined', parts.every((p) => p.isVideo) ? 'mp4' : 'm4a');
    if (!await _engine.runFfmpeg(HaleyStudioEdits.join([for (final p in parts) p.path], out)) || !File(out).existsSync()) {
      return 'Joining did not work.';
    }
    final it = StudioItem(path: out, title: parts.map((p) => p.title).join(' + '), origin: 'edit', created: _clock(), parent: parts.last.path);
    _items.add(it);
    await _save();
    _show(item: it);
    return 'Joined them into ${it.title}.';
  }

  void _endLoop() {
    _loop?.cancel();
    _loop = null;
  }

  Future<String> _startLoop(StudioAsk ask) async {
    final it = _pick(ask);
    final a = ask.a, b = ask.b;
    if (it == null || it.isVideo || a == null || b == null || !a.isFinite || !b.isFinite ||
        a < 0 || b - a < 0.2) {
      return 'Choose an audio range of at least 0.2 seconds to loop.';
    }
    final len = await _engine.durationOf(it.path);
    if (len == null || b > len) return 'That range is past the end of the audio.';
    if (_player.current != it.path) await _player.open(it.path, play: false);
    if (_player.current != it.path) return 'The player could not open ${it.title}.';
    _show(item: it);
    _endLoop();
    final start = Duration(milliseconds: (a * 1000).round()), end = Duration(milliseconds: (b * 1000).round());
    await _player.seek(start);
    await _player.play();
    if (!_player.playing) return 'The player could not start the loop.';
    var seeking = false;
    _loop = Timer.periodic(const Duration(milliseconds: 40), (_) async {
      if (_player.current != it.path) { _endLoop(); return; }
      if (seeking || !_player.playing || _player.position < end) return;
      seeking = true;
      try { await _player.seek(start); } on Object { _endLoop(); } finally { seeking = false; }
    });
    return 'Looping the selected range of ${it.title}.';
  }

  Future<String> _edit(StudioAsk ask) async {
    final it = _pick(ask);
    if (it == null) return _nothing(ask);
    final len = await _engine.durationOf(it.path);
    if (ask.a != null && !ask.a!.isFinite || ask.b != null && !ask.b!.isFinite) return 'Enter a valid edit value.';
    final ext = it.file.contains('.') ? it.file.split('.').last : 'm4a';
    late final List<String> args;
    late final String label;
    late final String out;
    switch (ask.action) {
      case 'trim' || 'trim_last' || 'cut_first' || 'cut_last':
        if (len == null) return 'I could not read how long ${it.title} is.';
        final (a, b) = switch (ask.action) {
          'trim' => (ask.a!, ask.b!.clamp(0, len).toDouble()),
          'trim_last' => ((len - ask.a!).clamp(0, len).toDouble(), len),
          'cut_first' => (ask.a!.clamp(0, len).toDouble(), len),
          _ => (0.0, (len - ask.a!).clamp(0, len).toDouble()),
        };
        if (b - a < 0.2) return 'That would leave nothing of ${it.title}.';
        out = await _newPath('${it.title} trimmed', ext);
        args = HaleyStudioEdits.trim(it.path, out, a, b);
        label = 'trimmed to ${_clock2(a)} to ${_clock2(b)}';
      case 'cut':
        if (len == null) return 'I could not read how long ${it.title} is.';
        if (ask.a! >= len) return '${it.title} is only ${_clock2(len)} long.';
        out = await _newPath('${it.title} cut', ext);
        if (ask.a! < 0 || ask.b! <= ask.a! || ask.a! == 0 && ask.b! >= len) return 'Choose a cut that leaves some audio.';
        args = ask.a! == 0 ? HaleyStudioEdits.trim(it.path, out, ask.b!, len)
            : ask.b! >= len ? HaleyStudioEdits.trim(it.path, out, 0, ask.a!)
            : HaleyStudioEdits.cut(it.path, out, ask.a!, ask.b!);
        label = 'with ${_clock2(ask.a!)} to ${_clock2(ask.b!)} cut out';
      case 'fade_in':
        if (ask.a == null || ask.a! <= 0 || len == null || ask.a! > len) return 'Choose a fade within the length of the clip.';
        out = await _newPath('${it.title} fade in', ext);
        args = HaleyStudioEdits.fadeIn(it.path, out, ask.a!);
        label = 'with a ${ask.a!.round()} second fade in';
      case 'fade_out':
        if (ask.a == null || ask.a! <= 0 || len == null || ask.a! > len) return 'Choose a fade within the length of the clip.';
        out = await _newPath('${it.title} fade out', ext);
        args = HaleyStudioEdits.fadeOut(it.path, out, ask.a!, len);
        label = 'with a ${ask.a!.round()} second fade out';
      case 'normalize':
        out = await _newPath('${it.title} normalized', ext);
        args = HaleyStudioEdits.normalize(it.path, out);
        label = 'with the volume evened out';
      case 'gain':
        final db = ask.a;
        if (db == null || db < -24 || db > 12) return 'Choose a gain between minus 24 and plus 12 decibels.';
        out = await _newPath('${it.title} gain', ext);
        args = HaleyStudioEdits.volume(it.path, out, db);
        label = 'with ${db.toStringAsFixed(1)} dB gain${db > 0 ? ' (check for clipping)' : ''}';
      case 'louder' || 'quieter':
        out = await _newPath('${it.title} ${ask.action}', ext);
        args = HaleyStudioEdits.volume(it.path, out, ask.action == 'louder' ? 6 : -6);
        label = ask.action == 'louder' ? 'louder' : 'quieter';
      case 'speed':
        out = await _newPath('${it.title} speed', ext);
        args = HaleyStudioEdits.speed(it.path, out, ask.a!);
        label = 'at ${ask.a} times speed';
      case 'reverse':
        out = await _newPath('${it.title} reversed', ext);
        args = HaleyStudioEdits.reverse(it.path, out);
        label = 'reversed';
      case 'convert':
        final fmt = ask.text == 'aac' ? 'm4a' : ask.text;
        if (fmt == null || !const {'mp3','wav','m4a','flac','ogg','opus','mp4','mov','mkv','webm'}.contains(fmt)) return 'Choose a supported output format.';
        if (HaleyStudioEdits.isVideo('x.$fmt') && !it.isVideo) return '${it.title} has no picture, so it cannot become a video.';
        out = await _newPath(it.title, fmt);
        args = HaleyStudioEdits.convert(it.path, out);
        label = 'as ${fmt.toUpperCase()}';
      case 'extract_audio':
        if (!it.isVideo) return '${it.title} is already sound only.';
        out = await _newPath('${it.title} audio', 'm4a');
        args = HaleyStudioEdits.extractAudio(it.path, out);
        label = 'sound track';
      default:
        return 'I do not know that edit.';
    }
    final scratch = await (await _engine.folder()).createTemp('.edit-');
    double? newLen;
    try {
      final temp = File('${scratch.path}/output.${out.split('.').last}');
      _stagedOutput = temp.path;
      final ok = await _engine.runFfmpeg([...args.take(args.length - 1), temp.path]);
      if (ok && await temp.exists() && await temp.length() > 0) newLen = await _engine.durationOf(temp.path);
      if (_cancelledEdit) return 'Cancelled before publishing a copy. The original is unchanged.';
      if (newLen == null || !newLen.isFinite || newLen <= 0) {
        return 'That edit did not work on ${it.title}; the original is unchanged.';
      }
      // Past this point the copy is publishing; a late Cancel cannot hide it.
      _stagedOutput = null;
      // Reserve the name exclusively before replacing our own empty placeholder.
      await File(out).create(exclusive: true);
      try {
        await temp.rename(out);
      } on FileSystemException {
        await File(out).delete();
        rethrow;
      }
    } on FileSystemException {
      return 'I could not save that edit. The original is unchanged.';
    } finally {
      try { await scratch.delete(recursive: true); } on FileSystemException { /* Only staged output. */ }
    }
    final made = StudioItem(path: out, title: '${it.title}, $label', origin: 'edit', created: _clock(), parent: it.path);
    _items.add(made);
    await _save();
    _show(item: made);
    HaleyUndo.instance.did(() async => identical(_current, made) ? Undone.done(await _undo()) : const Undone.gone());
    return 'Done: ${made.title}, now ${_clock2(newLen)}. The original is kept.';
  }
}
