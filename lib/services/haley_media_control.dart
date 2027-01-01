// Voice media controls for whatever app is playing (Pandora, VLC, Spotify and
// others): pause, resume, skip, previous, replay, seek, "what's playing",
// "play track 5" from the app's queue, and "play <something> on <app>" through
// the app's own search.
//
// Works through the apps' media sessions (channel haley/media), which Android
// opens to Haley once the owner turns on notification access for the "Haley
// message reader"; screen control is not needed. Every answer is confirmed by
// reading the player's state again: Haley says "done" only when the player
// shows it. Requests this cannot do (an app with no media session or search)
// return null so they fall through to Jarvis's goal loop, which can drive the
// app on screen and learn the steps as a skill.
//
// Reached as a first-slice answerer (owner turns only).
import 'haley_name_match.dart';
import 'haley_media_sleep_words.dart';
import 'package:flutter/services.dart';

import 'haley_default_services.dart';
import 'haley_arrival.dart';
import 'haley_undo.dart';

import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_polite.dart';

class MediaSessionInfo {
  const MediaSessionInfo({
    required this.package,
    required this.app,
    required this.state,
    this.title,
    this.artist,
    this.position = -1,
    this.duration = -1,
    this.idle = false,
  });

  factory MediaSessionInfo.fromMap(Map<Object?, Object?> m) => MediaSessionInfo(
        package: '${m['package'] ?? ''}',
        app: '${m['app'] ?? m['package'] ?? ''}',
        state: '${m['state'] ?? 'stopped'}',
        title: _str(m['title']),
        artist: _str(m['artist']),
        position: (m['position'] as num?)?.toInt() ?? -1,
        duration: (m['duration'] as num?)?.toInt() ?? -1,
        idle: m['idle'] == true,
      );

  static String? _str(Object? o) => o == null || '$o'.trim().isEmpty ? null : '$o'.trim();

  final String package;
  final String app;
  final String state;
  final String? title;
  final String? artist;
  final int position;
  final int duration;

  /// Open, with nothing in it: Google's own search app always has one. Only its name reaches it.
  final bool idle;

  bool get playing => state == 'playing' || state == 'buffering';
  String get what => title == null ? 'it' : artist == null ? title! : '$title by $artist';
}

/// One parsed media request.
class MediaAsk {
  const MediaAsk(this.action, {this.ms = 0, this.query, this.app, this.track, this.focus});
  final String action; // play pause next previous replay seek_by now queue search
  final int ms;
  final String? query;
  final String? app;
  final int? track;
  final String? focus;

  @override
  String toString() => 'MediaAsk($action, ms: $ms, query: $query, app: $app, track: $track)';
}

class HaleyMediaControl {
  /// [locked]: for the lock screen. Only what steers the player in use, and no title is said.
  HaleyMediaControl({MethodChannel? channel, Duration settle = const Duration(milliseconds: 900), this.locked = false})
      : _ch = channel ?? const MethodChannel('haley/media'),
        _settle = settle; // ignore: prefer_initializing_formals

  final bool locked;
  final MethodChannel _ch;
  final Duration _settle;

  /// One clock for a whole "open and play": waiting for the app's player and checking it started.
  static Duration budget = const Duration(seconds: 10);
  static int _generation = 0;

  /// A stop, or any new request, ends a wait in progress: nothing is started afterwards.
  static void cancelPending() => _generation++;

  /// Spoken app names to packages, for "on Pandora" / "in VLC".
  static const apps = <String, String>{
    'pandora': 'com.pandora.android',
    'vlc': 'org.videolan.vlc',
    'spotify': 'com.spotify.music',
    'youtube music': 'com.google.android.apps.youtube.music',
    'youtube': 'com.google.android.youtube',
    'amazon music': 'com.amazon.mp3',
    'audible': 'com.audible.application',
    'poweramp': 'com.maxmpz.audioplayer',
    'soundcloud': 'com.soundcloud.android',
    'tidal': 'com.aspiro.tidal',
    'deezer': 'deezer.android.app',
    'pocket casts': 'au.com.shiftyjelly.pocketcasts',
    'iheartradio': 'com.clearchannel.iheartradio.controller',
    'iheart': 'com.clearchannel.iheartradio.controller',
    'tunein': 'tunein.player',
    'plex': 'com.plexapp.android',
  };

  // ---- recognising ---------------------------------------------------------

  static String _clean(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[?!.,]+'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(HaleyPolite.opener, '').replaceFirst(HaleyPolite.closer, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static const _thing = r'(?:the |this |my )?(?:music|song|track|tune|station|podcast|episode|video|audio|player|playback|radio|channel|audiobook)';
  static const _go = r'(?:go|skip|jump|move|switch|change|take me|put on|play|give me)(?: (?:back|ahead|forward|on|over))?(?: to)?';
  static const _unit = r'(seconds?|secs?|minutes?|mins?)';
  static final _words = {'a': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'fifteen': 15, 'twenty': 20, 'thirty': 30, 'forty': 40, 'forty five': 45, 'fifty': 50, 'sixty': 60, 'ninety': 90};

  static int? _n(String s) => int.tryParse(s) ?? _words[s];

  static bool likedSongs(String text) => RegExp(
    r'^(?:play|put on) (?:my |the )?(?:liked songs|favou?rite songs)(?: (?:on|in|from|using) [a-z ]{2,22})?$',
  ).hasMatch(_clean(text));

  static MediaAsk naturalSearch(String query) {
    final genre = {'jazz', 'blues', 'classical', 'rock', 'country', 'pop', 'hip hop', 'reggae'}.contains(query);
    return MediaAsk('search', query: query, focus: genre ? 'genre' : null);
  }

  static MediaAsk? parse(String text) {
    final t = _clean(text);
    if (t.isEmpty || t.length > 120) return null;
    bool m(String p) => RegExp('^(?:$p)\$').hasMatch(t);
    if (parseHaleyMediaSleep(t) case final sleep?) {
      if (sleep.cancel) return const MediaAsk('sleep_cancel');
      final length = RegExp(r'^(\d{1,5}|[a-z]+(?: [a-z]+)?) (seconds?|secs?|minutes?|mins?|hours?|hrs?)$').firstMatch(sleep.duration!);
      final n = length == null ? null : _n(length[1]!);
      final unit = length?[2] ?? '';
      final ms = (n ?? 0) * (unit.startsWith('h') ? 3600000 : unit.startsWith('m') ? 60000 : 1000);
      return MediaAsk('sleep_set', ms: ms);
    }

    if (likedSongs(t)) {
      final named = RegExp(r' (?:on|in|from|using) ([a-z ]+)$').firstMatch(t)?[1];
      return MediaAsk('search', query: 'Liked Songs', app: named == null ? null : (_app(named) ?? named), focus: 'playlist');
    }

    final namedPause = RegExp('^pause(?: it| that| $_thing)? (?:on|in) ([a-z0-9 ]{2,30})\$').firstMatch(t);
    if (namedPause != null) {
      final spokenApp = namedPause.group(1)!.trim();
      return MediaAsk('pause', app: _app(spokenApp) ?? spokenApp);
    }
    if (m('pause(?: it| that| $_thing)?|stop $_thing|(?:stop|quit) playing(?: it| that| anything| everything| $_thing)?|stop (?:the )?playback')) return const MediaAsk('pause');
    // "Stop VLC", "pause spotify" (owner's phone, Dec 9 15:50): the player named, paused.
    final stopApp = RegExp(r'^(?:stop|pause) (?:the )?([a-z ]{2,20}?)(?: app| player)?$').firstMatch(t);
    if (stopApp != null && _app(stopApp.group(1)!) != null) return MediaAsk('pause', app: _app(stopApp.group(1)!));
    if (m('(?:resume|unpause|continue|keep playing)(?: it| $_thing)?|(?:play|start) (?:some |my |the )?music|play (?:it )?again from where (?:it|i) (?:stopped|left off)|(?:play|start) $_thing again|(?:hit )?play')) {
      return const MediaAsk('play');
    }
    if (m('(?:$_go )(?:the )?next (?:song|track|tune|episode|one|video|station)|(?:skip|next)(?: (?:this|that|the))?(?: (?:song|track|tune|episode|one|video|station))?|skip it|play the next (?:song|track|one|episode)|(?:next|skip) please')) {
      return t == 'next' ? null : const MediaAsk('next');
    }
    if (m('(?:$_go )(?:the |my )?(?:previous|last|prior) (?:song|track|tune|episode|one|video|station)|(?:previous|last|go back (?:a|one)|back (?:a|one)) (?:song|track|tune|episode|one)|(?:play )?the previous (?:song|track|one|episode)|previous')) {
      return const MediaAsk('previous');
    }
    if (m('(?:restart|replay) (?:this |the )?(?:song|track|episode|video)|start (?:it |this song |the song )?over|play (?:it|this|that) (?:again|from the (?:beginning|start))|replay|from the (?:beginning|top)')) {
      return const MediaAsk('replay');
    }
    final fwd = RegExp('^(?:skip|jump|go|fast forward|forward|move)(?: ahead| forward)? (?:by )?((?:\\d+|[a-z]+(?: [a-z]+)?)) $_unit(?: forward| ahead)?\$').firstMatch(t);
    if (fwd != null) {
      final ms = _ms(fwd.group(1)!, fwd.group(2)!);
      if (ms != null) return MediaAsk('seek_by', ms: ms);
    }
    final back = RegExp('^(?:rewind|go back|back|skip back|jump back)(?: by)? ((?:\\d+|[a-z]+(?: [a-z]+)?)) $_unit(?: back)?\$').firstMatch(t);
    if (back != null) {
      final ms = _ms(back.group(1)!, back.group(2)!);
      if (ms != null) return MediaAsk('seek_by', ms: -ms);
    }
    // The player's own buttons: shuffle, repeat, like, dislike.
    const loopThis = r'(?:repeat|loop|keep playing) (?:this|the) ';
    const putThis = r'(?:play|put) (?:this|the) ';
    if (m('$loopThis(?:song|track)|$putThis(?:song|track) on (?:repeat|loop)|(?:enable|turn on|set) repeat one')) {
      return const MediaAsk('button', query: 'repeat_one', track: 1);
    }
    if (m('$loopThis(?:album|playlist|queue)|$putThis(?:album|playlist|queue) on (?:repeat|loop)|(?:enable|turn on|set) repeat all')) {
      return const MediaAsk('button', query: 'repeat_all', track: 1);
    }
    if (m('(?:turn off|disable) repeat one|stop (?:repeating|looping) (?:this|the) (?:song|track)')) {
      return const MediaAsk('button', query: 'repeat_one', track: 0);
    }
    if (m('(?:turn off|disable) repeat all|stop (?:repeating|looping) (?:this|the) (?:album|playlist|queue)')) {
      return const MediaAsk('button', query: 'repeat_all', track: 0);
    }
    for (final (name, on, off) in const [
      ('shuffle', r'(?:turn on |enable |switch on )?shuffle(?: mode| on| (?:it|this|the (?:music|songs|playlist|album|queue)|my (?:music|songs|playlist)))?|turn shuffle on|play (?:it|this|the (?:playlist|album)) on shuffle',
          r'(?:turn off|disable|switch off|stop) (?:the )?shuffl(?:e|ing)(?: mode)?|turn shuffle off|shuffle off|unshuffle'),
      ('repeat', r'(?:turn on |enable )(?:repeat|loop)(?: mode)?|turn repeat on|(?:repeat|loop|keep playing) (?:this|the) (?:song|track|album|playlist)|(?:play|put) (?:this|the|it)(?: song| track| album| playlist)? on (?:repeat|loop)',
          r'(?:turn off|disable|stop) (?:the )?(?:repeat|loop)(?:ing)?(?: mode)?|turn repeat off|repeat off|stop (?:repeating|looping) (?:this|the) (?:song|track|album|playlist)'),
      ('like', r'(?:like|favou?rite|heart|thumbs up) (?:this|the|that) (?:song|track|tune|video|episode)|(?:give|i give) (?:this|it)(?: song| track)? a thumbs up|add (?:this|the) (?:song|track) to my (?:favou?rites|liked songs)|thumbs up',
          r'(?:unlike|unfavou?rite) (?:this|the|that) (?:song|track|tune|video|episode)'),
      ('dislike', r'(?:dislike|thumbs down) (?:this|the|that) (?:song|track|tune|video)|give (?:this|it)(?: song| track)? a thumbs down|thumbs down', r'(?!)'),
    ]) {
      if (m(on)) return MediaAsk('button', query: name, track: 1);
      if (m(off)) return MediaAsk('button', query: name, track: 0);
    }
    if (m('rewind|rewind (?:it|a bit|a little)')) return const MediaAsk('seek_by', ms: -15000);
    if (m('fast forward|fast forward (?:it|a bit|a little)|skip ahead(?: a bit)?')) return const MediaAsk('seek_by', ms: 30000);
    if (m('(?:whats|what is|what song is|which song is|what track is|whos|who is) (?:playing|this(?: song| track)?|singing(?: this)?|the song(?: playing)?|on)(?: right now| now)?|what (?:song|track) is (?:this|playing)(?: right now| now)?|name (?:this|that) song|who sings this')) {
      return const MediaAsk('now');
    }
    // "open audible and play my book", "start spotify and play", "play my audiobook on audible",
    // "resume my book in audible": the named app's own player is told to play. Any installed
    // app, by its name. A specific title ("play dune on audible") goes to the app's search below.
    const mine = r'(?:(?:it|something|anything|my|the|some|that|this) ?)?(?:book|audiobook|audio book|music|songs?|podcast|show|episode|station|radio|playlist|stuff|where i left off)?';
    final open = RegExp('^(?:open|launch|start|go to) (?:the )?([a-z0-9 ]{2,30}?)(?: app)? and (?:play|resume|continue|start)(?: playing)? ?(.*)\$').firstMatch(t);
    if (open != null) {
      final rest = open.group(2)!.trim();
      if (rest.isEmpty || RegExp('^$mine\$').hasMatch(rest)) return MediaAsk('open_play', app: open.group(1)!.trim());
      return MediaAsk('search', query: _strip(rest), app: open.group(1)!.trim());
    }
    final resume = RegExp('^(?:play|resume|continue|start) ($mine) (?:on|in|from|using|with) (?:the )?([a-z0-9 ]{2,30}?)(?: app)?\$').firstMatch(t);
    if (resume != null && resume.group(1)!.trim().isNotEmpty) return MediaAsk('open_play', app: resume.group(2)!.trim());
    final track = RegExp(r'^play (?:track|song|number|episode)(?: number)? (\d+|[a-z]+)$').firstMatch(t);
    if (track != null) {
      final n = _n(track.group(1)!);
      if (n != null && n > 0) return MediaAsk('queue', track: n);
    }
    // "play <query> on <app>", "play my rock station", "play <query> in vlc".
    final on = RegExp(r'^(?:play|put on|start) (.{2,60}?) (?:on|in|from|using) ([a-z ]{2,20})$').firstMatch(t);
    if (on != null) {
      final app = _app(on.group(2)!);
      if (app != null) return MediaAsk('search', query: _strip(on.group(1)!), app: app);
    }
    // "VLC, Crown of Hell" (owner's phone, Dec 9 14:56: it went to the chat model): a player's
    // name, then what to play in it.
    final named = RegExp(r'^(?:play |put on )?(?:on |in )?([a-z ]{2,20}?),? (.{2,60})$').firstMatch(t);
    if (named != null && _app(named.group(1)!) != null &&
        !RegExp(r'^(?:app|player|is|was|and|or|to|for|please|pause|stop|next|previous|play|resume|skip|back|louder|quieter|volume)\b')
            .hasMatch(named.group(2)!)) {
      return MediaAsk('search', query: _strip(named.group(2)!), app: _app(named.group(1)!));
    }
    final station = RegExp(r'^(?:play|put on|start) (?:my |the )?(.{2,40}) (station|channel|playlist|radio|album|podcast)$').firstMatch(t);
    if (station != null) return MediaAsk('search', query: '${station.group(1)} ${station.group(2)}'.trim());
    return null;
  }

  static String _strip(String q) => q.replaceFirst(RegExp(r'^(?:my|the|some) '), '').trim();

  static String? _app(String spoken) {
    final s = spoken.trim().replaceFirst(RegExp(r'^the '), '').replaceFirst(RegExp(r' (?:app|player)$'), '');
    return apps.containsKey(s) ? s : null;
  }

  static int? _ms(String n, String unit) {
    final v = _n(n.trim());
    if (v == null || v <= 0) return null;
    return v * (unit.startsWith('m') ? 60000 : 1000);
  }

  bool wants(String text) {
    final ask = parse(text);
    return ask != null && (!locked || const {'play', 'pause', 'next', 'previous', 'replay', 'seek_by', 'button'}.contains(ask.action));
  }

  Future<HaleyTurnResult?> answer(String text, {bool Function()? stillActive}) async {
    final ask = wants(text) ? parse(text) : null;
    if (ask == null) return null;
    final spoken = await run(ask, stillActive: stillActive);
    return spoken == null ? null : HaleyTurnResult(spoken);
  }

  // ---- doing ---------------------------------------------------------------

  static const _needsAccess =
      'I could not control that player. Turn on notification access for the Haley message reader in Permissions so I can reach the player.';

  /// Without notification access: Android's media key to the player in use, and only what can
  /// be heard said (whether sound is playing), never the app or the track.
  Future<String> _byKey(String action) async {
    if (!const {'play', 'pause', 'next', 'previous'}.contains(action)) return _needsAccess;
    final r = await _call('mediaKey', {'action': action});
    if ('${r['status']}' != 'OK') return _needsAccess;
    final active = r['active'] == true, before = r['before'] == true;
    final see = locked ? '' : ' To hear what it is, turn on notification access for the Haley message reader.';
    return switch (action) {
      'pause' => active ? 'I pressed pause, but sound is still playing.' : before ? 'Paused.' : 'Nothing was playing.',
      'play' => active ? 'Playing.$see' : 'I pressed play, but nothing started. Open your music app first, then say play.',
      _ => active ? 'I pressed ${action == 'next' ? 'next' : 'previous'}. Sound is playing.$see' : 'I pressed ${action == 'next' ? 'next' : 'previous'}, but nothing is playing.',
    };
  }

  Future<Map<Object?, Object?>> _call(String method, [Map<String, Object?>? args]) async {
    try {
      return await _ch.invokeMapMethod<Object?, Object?>(method, args) ?? const {'status': 'ERROR'};
    } on PlatformException {
      return const {'status': 'ERROR'};
    } on MissingPluginException {
      return const {'status': 'ERROR'};
    }
  }

  Future<(String, List<MediaSessionInfo>)> _state() async {
    final r = await _call('state');
    final list = [for (final s in (r['sessions'] as List?) ?? const []) MediaSessionInfo.fromMap(s as Map)];
    return ('${r['status']}', list);
  }

  Future<MediaSessionInfo?> _session(String? package) async {
    final (_, list) = await _state();
    if (package == null) return list.where((s) => !s.idle).firstOrNull;
    for (final s in list) {
      if (s.package == package) return s;
    }
    return null;
  }

  /// [said] is only "play" (not what, nor where), and a player is open to carry on.
  static Future<bool> carriesOn(String said) async {
    final ask = parse(said);
    return ask?.action == 'play' && ask?.app == null && await HaleyMediaControl()._session(null) != null;
  }

  /// The spoken answer, or null to let the goal loop try (on screen).
  Future<String?> run(MediaAsk ask, {bool Function()? stillActive}) async {
    cancelPending();
    final generation = _generation;
    bool active() => generation == _generation && (stillActive?.call() ?? true);
    switch (ask.action) {
      case 'sleep_set':
      case 'sleep_cancel':
        if (locked || !active()) return 'Unlock your phone to change the media sleep timer.';
        final cancel = ask.action == 'sleep_cancel';
        if (!cancel && (ask.ms < 1000 || ask.ms > 24 * 3600000)) {
          return 'Give the media sleep timer a duration from one second to 24 hours.';
        }
        final r = await _call(cancel ? 'cancelSleepTimer' : 'setSleepTimer',
            cancel ? null : {'ms': ask.ms});
        return switch (r['status']) {
          'SCHEDULED' => 'Media sleep timer set for ${_sleepLength(ask.ms)}. It will pause the current ${r['app']} session if it is still playing.',
          'CANCELED' => 'Media sleep timer canceled.',
          'NONE' => 'There is no media sleep timer to cancel.',
          'LOCKED' => 'Unlock your phone to change the media sleep timer.',
          'NEEDS_ACCESS' => 'Turn on notification access in Permissions so I can identify and pause the current player. I did not set a media sleep timer.',
          'NEEDS_EXACT_ALARM' => 'Android did not allow an exact alarm. I did not set a media sleep timer.',
          'NO_PLAYER' => 'Start playing something in a music or video app first.',
          'MULTIPLE' => 'More than one app is playing. Pause the other apps, then ask again.',
          'UNSUPPORTED' => 'Your current player does not offer a pause control. I did not set a media sleep timer.',
          _ => cancel ? 'I could not confirm the media sleep timer was canceled.' : 'I could not set a media sleep timer.',
        };
      case 'now':
        final (status, all) = await _state();
        final list = [for (final s in all) if (!s.idle) s];
        if (status == 'NEEDS_ACCESS') return _needsAccess;
        if (status != 'OK') return 'I could not read the player state.';
        if (list.isEmpty) return 'Nothing is playing right now.';
        final s = list.first;
        if (s.title == null) return '${s.app} is ${s.state}, but it is not saying what the track is.';
        if (s.state == 'playing') return 'Playing ${s.what}, in ${s.app}.';
        if (s.state == 'paused') return 'Paused on ${s.what}, in ${s.app}.';
        return '${s.app} reports ${s.state} for ${s.what}.';
      case 'queue':
        return _playTrack(ask.track!);
      case 'button':
        return _button(ask.query!, on: ask.track != 0);
      case 'search':
        if (locked || !active()) return 'Unlock your phone before starting a different sound or song.';
        final player = ask.app ?? await _usual();
        if (!active()) return 'I stopped before starting playback.';
        final reply = await _search(ask.query!, player, focus: ask.focus, active: active);
        if (reply == null && ask.focus == 'playlist') {
          return 'Your music app did not offer to play Liked Songs. Open its library and select Liked Songs there.';
        }
        return reply;
      case 'open_play':
        return _openAndPlay(ask.app!);
      case 'play' when ask.app == null && !locked:
        // Nothing to carry on with: the owner's own music app is opened and told to play.
        final usual = await _usual();
        if (usual != null && await _session(null) == null) return await _openAndPlay(usual) ?? await _transport(ask);
        return _transport(ask);
      default:
        return _transport(ask);
    }
  }

  static String _sleepLength(int ms) {
    final (n, unit) = ms % 3600000 == 0 ? (ms ~/ 3600000, 'hour')
        : ms % 60000 == 0 ? (ms ~/ 60000, 'minute') : (ms ~/ 1000, 'second');
    return '$n $unit${n == 1 ? "" : "s"}';
  }

  /// One of the player's own buttons. Android does not say what it did, so only the press is said.
  Future<String> _button(String name, {required bool on}) async {
    final r = await _call('button', {'name': name, 'on': on});
    final app = '${r['app'] ?? 'the player'}';
    final setting = switch (name) { 'repeat_one' => 'repeat one', 'repeat_all' => 'queue repeat', _ => name };
    final spokenSetting = setting[0].toUpperCase() + setting.substring(1);
    final receipt = r['receipt'];
    if (r['status'] == 'OK' && receipt is String && receipt.isNotEmpty) {
      for (var read = 0; read < 2; read++) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
        final state = await _call('buttonState', {'receipt': receipt});
        if (state['status'] == 'VERIFIED') {
          return '$spokenSetting is ${on ? 'on' : 'off'} in $app.';
        }
        if (state['status'] == 'PLAYER_CHANGED') break;
      }
    }
    return switch ('${r['status']}') {
      'OK' => 'I sent ${r['label'] ?? setting} to $app. The player hasn’t confirmed the change.',
      'MODE_UNKNOWN' => 'I can’t tell which mode that button will set in $app. I left playback unchanged.',
      'PLAYER_CHANGED' => 'The active player changed. I left playback unchanged.',
      'AMBIGUOUS_PLAYER' => 'More than one player is active. I left playback unchanged.',
      'ALREADY' => switch (name) { 'like' => on ? 'It is already liked in $app.' : 'It is not liked in $app.', _ => '$spokenSetting is already ${on ? 'on' : 'off'} in $app.' },
      'UNSUPPORTED' => '$app does not offer $setting to other apps.',
      'NEEDS_ACCESS' => _needsAccess,
      'NO_SESSION' => 'Nothing is playing right now.',
      'UNKNOWN' => 'I couldn’t verify whether $app received $setting. I didn’t retry.',
      _ => 'I could not reach the player.',
    };
  }

  /// The owner's default music app, as the name it goes by here.
  static Future<String?> _usual() async {
    final app = await HaleyDefaultServices.instance.chosen(DefaultKind.music);
    return app == null ? null : apps.entries.where((e) => e.value == app.id).firstOrNull?.key;
  }

  Future<String?> _transport(MediaAsk ask) async {
    final named = ask.app;
    final package = named == null ? null : apps[named];
    if (named != null && package == null) {
      return 'I cannot identify the player named $named. I left the current playback alone.';
    }
    // Before a pause the player the card asked to wait is not started again only to be looked at.
    final looked = await _call('state', {if (ask.action == 'pause') 'for': 'pause'});
    final players = [for (final s in (looked['sessions'] as List?) ?? const []) MediaSessionInfo.fromMap(s as Map)];
    final before = players.where((s) => package == null ? !s.idle : s.package == package).firstOrNull;
    final wasPlaying = before?.playing == true || looked['waited'] == true;
    final r = await _call('control', {
      'action': ask.action, 'ms': ask.ms,
      if (package != null) 'package': package,
    });
    final status = '${r['status']}';
    switch (status) {
      case 'NEEDS_ACCESS':
        return package == null ? _byKey(ask.action) : _needsAccess;
      case 'UNKNOWN':
        return 'I sent ${_verb(ask.action)} to ${before?.app ?? 'the player'}, but it stopped answering, so I cannot tell whether it took.';
      case 'AMBIGUOUS':
        return 'More than one player is open there, so I left it alone rather than guess.';
      case 'NO_SESSION':
        // Locked, no app can be opened to play in: Android's own key wakes the player used last.
        if (named == null && (locked || ask.action == 'play')) return _byKey(ask.action);
        return named == null ? 'Nothing is playing right now.' : '${_title(named)} has not offered a player I can control.';
      case 'UNSUPPORTED':
        return '${before?.app ?? 'That app'} does not offer ${_verb(ask.action)} to other apps.';
      case 'OK':
        break;
      default:
        return 'I could not reach the player.';
    }
    await Future<void>.delayed(_settle);
    if (package != null && r['package'] != package) {
      return 'I could not verify which player received the request.';
    }
    final returnedPackage = r['package'] as String? ?? before?.package;
    final after = await _session(package ?? returnedPackage);
    final app = after?.app ?? before?.app ?? 'The player';
    if (after == null) return '$app did not confirm the ${_verb(ask.action)}.';
    final ok = switch (ask.action) {
      'play' => after.playing,
      'pause' => !after.playing,
      'next' => after.title != before?.title || (after.position >= 0 && after.position < 5000),
      'previous' => after.title != before?.title || (after.position >= 0 && after.position < 5000),
      'replay' => after.position >= 0 && after.position < 5000,
      'seek_by' => before != null && before.position >= 0 && after.position >= 0 &&
          (ask.ms > 0 ? after.position > before.position + ask.ms ~/ 3 : after.position < before.position + ask.ms ~/ 3),
      _ => false,
    };
    if (!ok) return 'I asked $app to ${_verb(ask.action)}, but it has not changed yet.';
    final other = switch (ask.action) { 'play' => 'pause', 'pause' => 'play', _ => null };
    if (other != null && wasPlaying != after.playing) {
      HaleyUndo.instance.did(() async {
        final now = await _session(after.package);
        if (now == null || now.playing != after.playing) return const Undone.gone();
        final said = await _call('control', {'action': other, 'package': after.package});
        return said['status'] == 'OK' ? Undone.done(other == 'play' ? '$app is playing again.' : '$app is paused again.') : Undone.failed('$app did not take it.');
      });
    }
    return switch (ask.action) {
      'play' => locked ? 'Playing.' : 'Playing ${after.what}.',
      'pause' => 'Paused.',
      'next' || 'previous' => after.title == null || locked ? 'Done.' : 'Now playing ${after.what}.',
      'replay' => 'From the top.',
      _ => ask.ms > 0 ? 'Skipped ahead ${_secs(ask.ms)}.' : 'Went back ${_secs(-ask.ms)}.',
    };
  }

  static String _secs(int ms) => ms % 60000 == 0 ? '${ms ~/ 60000} minute${ms == 60000 ? '' : 's'}' : '${ms ~/ 1000} seconds';

  static String _verb(String a) => switch (a) {
        'play' => 'play',
        'pause' => 'pause',
        'next' => 'skip',
        'previous' => 'go back a track',
        'replay' => 'restart the track',
        _ => 'seek',
      };

  Future<String?> _playTrack(int n) async {
    final q = await _call('queue');
    final status = '${q['status']}';
    if (status == 'NEEDS_ACCESS') return _needsAccess;
    if (status == 'NO_SESSION') return 'Nothing is playing, so there is no track list to pick from.';
    final items = (q['items'] as List?) ?? const [];
    if (items.isEmpty) return null; // no queue offered: let the goal loop try on screen
    if (n > items.length) return 'The list only has ${items.length} tracks.';
    final item = items[n - 1] as Map;
    final pkg = '${q['package']}';
    final r = await _call('playQueueItem', {'package': pkg, 'id': item['id']});
    if ('${r['status']}' != 'OK') return 'The player would not jump to track $n.';
    await Future<void>.delayed(_settle);
    final after = await _session(pkg);
    final want = '${item['title'] ?? ''}';
    if (after != null && after.state == 'playing' && want.isNotEmpty && after.title == want) {
      return 'Playing track $n, $want.';
    }
    return 'I asked for track $n, but the player has not switched yet.';
  }

  static const _accessLost =
      'I lost access to the player while I was waiting, so I stopped. Nothing was started.';

  /// "Open Audible and play my book": finds the one app meant, brings it forward, waits for
  /// its own player, tells that player to play and says what the player then reports.
  ///
  /// Null only when no such app is installed, which is known before anything is done, so the
  /// request may take its ordinary route. Every later outcome is said as it is and ends here.
  Future<String?> _openAndPlay(String app) async {
    final mine = _generation; // a stop said while the apps are looked up counts too
    final found = await _call('appsNamed', {'package': apps[app], 'app': app});
    final list = [for (final a in (found['apps'] as List?) ?? const []) a as Map];
    if (list.isEmpty) return null;
    if (list.length > 1) {
      final names = [for (final a in list) '${a['label']}'];
      final labels = HaleyNameMatch.unique(names);
      return HaleyNameMatch.instance.choose('media_app', app, labels, (pick) async {
        final a = list[labels.indexOf(pick)];
        return await _playIn('${a['package']}', '${a['label']}') ?? '${a['label']} is not on this phone any more.';
      });
    }
    return _playIn('${list.first['package']}', '${list.first['label'] ?? _title(app)}', asked: mine);
  }

  Future<String?> _playIn(String pkg, String name, {int? asked}) async {
    final mine = asked ?? _generation;
    final clock = Stopwatch()..start();
    bool stale() => mine != _generation;
    String stopped(String name) => 'I stopped waiting for $name. Nothing more was started.';

    var (status, sessions) = await _state();
    if (status == 'NEEDS_ACCESS') return _needsAccess;
    if (stale()) return stopped(name);
    var opened = const <Object?, Object?>{};
    final up = await HaleyArrival.open(() async {
      opened = await _call('launch', {'package': pkg});
      return opened['status'] == 'OK';
    }, package: pkg);
    if (!up && opened['status'] == 'OK') return 'I asked Android to open $name twice, but it did not come up.';
    switch ('${opened['status']}') {
      case 'OK':
        break;
      case 'NOT_INSTALLED':
        return null;
      default:
        return 'I could not open $name.';
    }
    // Its own player, and only its own.
    while (true) {
      if (stale()) return stopped(name);
      (status, sessions) = await _state();
      if (status == 'NEEDS_ACCESS') return _accessLost;
      final its = sessions.where((s) => s.package == pkg).length;
      if (its > 1) return '$name has more than one player open, so I left it alone rather than guess.';
      if (its == 1) break;
      if (clock.elapsed + _settle >= budget) {
        return 'I opened $name, but it has not offered a player to control yet. Press play there once and I can take it from then on.';
      }
      await Future<void>.delayed(_poll);
    }
    if (stale()) return stopped(name);
    final r = await _call('control', {'action': 'play', 'package': pkg});
    switch ('${r['status']}') {
      case 'OK':
        break;
      case 'NEEDS_ACCESS':
        return _accessLost;
      case 'UNSUPPORTED':
        return 'I opened $name, but it does not let other apps start playback.';
      case 'NO_SESSION':
        return 'I opened $name, but its player went away before I could start it.';
      default:
        // Sent or not, the outcome is unknown: said as such, and not tried another way.
        return 'I opened $name and sent play, but I cannot tell whether it took.';
    }
    do {
      await Future<void>.delayed(_settle);
      if (stale()) return stopped(name);
      final after = await _session(pkg);
      if (after != null && after.playing) return 'Playing ${after.title == null ? 'in $name' : '${after.what} in $name'}.';
    } while (clock.elapsed + _settle < budget);
    return 'I told $name to play, but it has not started yet.';
  }

  Duration get _poll => _settle == Duration.zero ? Duration.zero : const Duration(milliseconds: 500);

  static final _mediaWords = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);

  static List<String> _mediaTokens(String words) => _mediaWords
      .allMatches(words.toLowerCase().replaceAll(RegExp("['\u2019]"), ''))
      .map((match) => match[0]!).toList();

  /// Readback proof needs whole, ordered telling words from the track or
  /// artist. A similar title or a missing title is not a confirmation.
  static bool confirms(String query, MediaSessionInfo? now) {
    if (now == null || !now.playing || now.title == null) return false;
    final title = _mediaTokens(now.title!);
    if (title.isEmpty) return false;
    final artist = _mediaTokens(now.artist ?? '');
    final words = _mediaTokens(query).where((w) =>
        w.runes.length > 1 &&
        !const {'the', 'my', 'some', 'by', 'of', 'and', 'station', 'radio', 'book', 'audiobook', 'album', 'song', 'playlist', 'podcast', 'music'}
            .contains(w)).toList();
    if (words.isEmpty) return false;
    bool inOrder(Iterable<String> tokens) {
      var at = 0;
      for (final token in tokens) {
        if (token == words[at] && ++at == words.length) return true;
      }
      return false;
    }

    return inOrder(title.followedBy(artist)) || inOrder(artist.followedBy(title));
  }

  Future<String?> _search(String query, String? app, {String? focus, required bool Function() active}) async {
    final pkg = app == null ? null : apps[app];
    if (app != null && pkg == null) return null; // an app outside the known players: no search hand-off to try
    // No title, no request: an empty search means "play anything" to Android.
    if (query.trim().isEmpty) return 'Which title should I play?';
    if (!active()) return 'I stopped before starting playback.';
    final r = await _call('playFromSearch', {
      'package': pkg, 'query': query, if (focus != null) 'focus': focus,
    });
    final status = '${r['status']}';
    final name = app == null ? 'the player' : _title(app);
    switch (status) {
      case 'NO_APP':
        return '$name is not installed.';
      case 'UNSUPPORTED':
        return null; // the app has no search hand-off: let the goal loop drive it on screen
      case 'OK' || 'LAUNCHED':
        break;
      default:
        return pkg == null ? null : 'I could not reach $name.';
    }
    await Future<void>.delayed(status == 'LAUNCHED' ? _settle * 3 : _settle);
    if (!active()) return 'I stopped checking the player.';
    final after = await _session('${r['package'] ?? pkg ?? ''}'.isEmpty ? null : '${r['package'] ?? pkg}');
    if (!active()) return 'I stopped checking the player.';
    // "Playing" is said only when the player shows the thing that was asked for. Something
    // else still playing, or a player that does not say what it plays, is not proof.
    if (confirms(query, after)) return 'Playing ${after!.what} on ${after.app}.';
    final asked = 'I asked $name to play $query.';
    if (after != null && after.playing) {
      return after.title == null
          ? '$asked Something is playing, but it does not say what, so I cannot confirm it.'
          : '$asked It is playing ${after.what}, so I cannot confirm that is it.';
    }
    return status == 'LAUNCHED' ? '$asked It opened, but it has not started playing yet.' : '$asked It has not started yet.';
  }

  static String _title(String app) => app == 'vlc' ? 'VLC' : app.split(' ').map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
}
