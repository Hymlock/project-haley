import 'package:flutter/services.dart';

import 'haley_shell.dart';

/// What was asked of one of the phone's volumes. [op]: raise, lower, set, mute, unmute or read.
/// [stream]: media, ring, notification, alarm, system or call; '' is whatever is in use (the call
/// while there is one, otherwise media). [percent]: the level for set, the step for raise and lower.
typedef VolumeAsk = ({String op, String stream, int? percent});

/// Every volume of the phone by voice, the same on her screen, on the wake card and on the lock
/// screen: Android's own audio service does it, which needs no unlock and no Screen Control.
abstract final class HaleyVolume {
  static const _kinds = {
    'media': 'media', 'music': 'media', 'video': 'media', 'movie': 'media', 'song': 'media', 'podcast': 'media', 'audiobook': 'media',
    'ring': 'ring', 'ringer': 'ring', 'ringtone': 'ring', 'ringing': 'ring',
    'notification': 'notification', 'notifications': 'notification',
    'alarm': 'alarm', 'alarms': 'alarm', 'system': 'system', 'call': 'call', 'in-call': 'call', 'in call': 'call',
  };
  static final _kind = '(${_kinds.keys.map(RegExp.escape).join('|')})';
  static const _level = r'(?:(?:volume|sound|audio)(?: levels?)?|volumes|sounds)';
  static const _my = r'(?:(?:the|my|your|this|that|its) )?(?:(?:phone|phones|device) )?';

  /// Something with a volume: "the volume", "my ringtone volume", "the music", "volume of the alarm".
  static final _it = '(?:$_my(?:$_kind )?$_level(?: (?:on|of|for) (?:the |my |this )?(?:phone|$_kind(?: $_level)?))?|$_my$_kind|it|that|this|(?:the |my )?phone|everything)';

  /// The same, with the word volume in it: "fifty percent" alone says nothing about sound.
  static final _named = '(?:$_my(?:$_kind )?$_level(?: (?:on|of|for) (?:the |my |this )?(?:phone|$_kind(?: $_level)?))?)';
  static const _turn = r'(?:turn|crank|bring|put|pump|push|bump|nudge|kick|jack|move)';
  static const _more = r'(?: (?:(a lot|way|much|all the way)|(?:by )?(\d{1,3})(?: ?%| percent| points?)?))?';
  static const _to = r'(?:(\d{1,3})(?: ?%| percent)?|(?:the |its )?(full|max|maximum|highest|top|half|halfway|middle|minimum|min|lowest|zero)(?: (?:volume|level|blast))?)';

  static RegExp _r(String p) => RegExp('^(?:$p)\$');
  static final _up = _r('$_turn $_it (?:back |all the way |way )?up$_more|$_turn up $_it$_more|(?:turn|crank) up|(?:raise|increase|boost|up) $_it$_more|$_named (?:up|louder|higher)$_more|(?:make |turn )?(?:$_it )?(?:(a lot|much|way) )?louder');
  static final _down = _r('$_turn $_it (?:back |all the way |way )?down$_more|$_turn down $_it$_more|turn down|(?:lower|decrease|reduce|drop) $_it$_more|$_named (?:down|quieter|softer|lower)$_more|(?:make |turn )?(?:$_it )?(?:(a lot|much|way) )?(?:quieter|softer)');
  static final _set = _r('(?:(?:set|turn|put|change|make|bring|raise|lower|increase|decrease|keep) )?$_named (?:(?:up|down) )?(?:(?:to|at|on) )?$_to|$_to $_named'
      '|(?:turn|crank|put|bring) (?:it|$_my$_kind) (?:(?:up|down) )?(?:to|at) $_to');
  static final _mute = _r('mute(?: $_it)?|(?:silence|shush|cut|kill) (?:$_named|$_my(?:music|video|song|movie|podcast))|turn (?:off $_named|$_named off)');
  static final _unmute = _r('unmute(?: $_it)?|turn (?:(?:back )?on $_named|$_named (?:back )?on)|(?:sound|volume|audio) (?:back )?on');
  static final _read = _r('(?:whats|what is|how (?:high|loud) is|check|tell me) $_named(?: (?:at|set to|set at|on))?(?: (?:right )?now)?');

  /// [t] as the everyday commands have it: lower case, no apostrophes, politeness and softeners off.
  static VolumeAsk? parse(String t) {
    if (t.length > 90) return null;
    for (final (op, re) in [('set', _set), ('raise', _up), ('lower', _down), ('unmute', _unmute), ('mute', _mute), ('read', _read)]) {
      final m = re.firstMatch(t);
      if (m == null) continue;
      final stream = _stream(t);
      // A call has its own mute button, and a silenced alarm is one that does not wake anybody.
      if (op == 'mute' && const {'call', 'alarm'}.contains(stream)) return null;
      final n = _number(t);
      if (op == 'set') {
        final named = RegExp(r'\b(full|max|maximum|highest|top|half|halfway|middle|minimum|min|lowest|zero)\b').firstMatch(t)?[1];
        final to = switch (named) { null => n, 'half' || 'halfway' || 'middle' => 50, 'minimum' || 'min' || 'lowest' || 'zero' => 0, _ => 100 };
        return to == null || to > 100 ? null : (op: op, stream: stream, percent: to);
      }
      if (op == 'raise' || op == 'lower') {
        // "Down by three" counts the phone's own steps, as its volume keys do; three percent is less than one.
        final notches = n != null && n <= 10 && !RegExp(r'\d ?%|percent').hasMatch(t);
        final step = t.contains('all the way') ? 100 : notches ? (n * 100 / 15).round() : n ?? (RegExp(r'\b(?:a lot|way|much)\b').hasMatch(t) ? 35 : 20);
        return (op: op, stream: stream, percent: step.clamp(1, 100));
      }
      return (op: op, stream: stream, percent: null);
    }
    return null;
  }

  static String _stream(String t) => _kinds[RegExp('\\b$_kind\\b').firstMatch(t)?[1] ?? ''] ?? '';
  static int? _number(String t) => int.tryParse(RegExp(r'\b(\d{1,3})\b').firstMatch(t)?[1] ?? '');

  static const _channel = MethodChannel('haley/media');
  static Future<int?> _ask(String action, String stream, [int? percent]) async {
    try {
      return await _channel.invokeMethod<int>('volume', {'action': action, 'percent': ?percent, if (stream.isNotEmpty) 'stream': stream});
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// How long a phone may take to apply a level it accepted (owner's phone, Dec 10).
  static Duration settle = const Duration(milliseconds: 400);

  /// Does it and says the level Android reports afterwards, never the one that was asked for.
  static Future<String> run(VolumeAsk ask, {Future<String?> Function(String command)? shell}) async {
    final (:op, :percent, :stream) = ask;
    // Pin the active stream once. A call can end while Android settles or
    // before undo, and the shell fallback can adjust only the music stream.
    var target = stream;
    if (stream.isEmpty) {
      try {
        final selected = await _channel.invokeMethod<Object?>('volumeTarget');
        if (selected == 'call' || selected == 'media') target = selected as String;
      } on MissingPluginException {
        // Older bridges can still handle the default stream directly.
      } on PlatformException {
        // Android did not say: the default stream, as before. Only a known call rules the media shell out.
      }
    }
    final said = target == 'call' ? target : stream;
    final name = said.isEmpty || said == 'media' ? 'Volume' : '${said[0].toUpperCase()}${said.substring(1)} volume';
    final was = await _ask('read', target);
    if (was == null || was < 0) return 'I could not change the volume here.';
    if (op == 'read') return was == 0 ? '$name is off.' : '$name is at $was percent.';
    final want = switch (op) { 'raise' => was + percent!, 'lower' => was - percent!, 'mute' => 0, 'unmute' => null, _ => percent! }?.clamp(0, 100);
    if (op == 'raise' && was >= 100) return '$name is already all the way up.';
    if (op == 'lower' && was <= 0) return '$name is already off.';
    var now = await _ask(op, target, percent);
    if (now == refused) return 'Android wants Do Not Disturb access for that one. Turn it on in Permissions, then ask again.';
    // Within one of the phone's own steps; a louder or quieter only has to have moved.
    bool took() => now != null && now >= 0 && switch (op) { 'raise' => now > was, 'lower' => now < was, 'unmute' => now > 0, _ => (now - want!).abs() <= 8 };
    if (!took()) {
      await Future<void>.delayed(settle);
      now = await _ask('read', target) ?? now;
    }
    // Android did not take it from the app: the owner's shell route, where it is on.
    if (!took() && want != null && (target == 'media' || target.isEmpty)) {
      try {
        if (await shellVolume(shell ?? ((c) => HaleyShell.run(c)), want / 100)) now = await _ask('read', target) ?? now;
      } on StateError {
        // said below, from the level itself
      }
    }
    if (now == null || now < 0) return 'I could not change the volume here.';
    if (!took()) return 'I asked Android, but it left ${name == 'Volume' ? 'the volume' : 'the ${name.toLowerCase()}'} at $now percent.';
    if (now == 0) return name == 'Volume' ? 'Media sound is muted.' : '$name is off.';
    return '$name at $now percent.';
  }

  /// What the phone answers when a ring or notification level needs Do Not Disturb access.
  static const refused = -3;

  /// Volume through the shell: media stream, 0 to 1. True when the phone reports the level, false when
  /// the shell is not there (nothing was written), and a [StateError] when it was written but could not
  /// be confirmed.
  static Future<bool> shellVolume(Future<String?> Function(String) shell, double v) async {
    final got = await shell('cmd media_session volume --stream 3 --get');
    final range = got == null ? null : RegExp(r'\[(\d+)\.\.(\d+)\]').firstMatch(got);
    if (range == null) return false;
    final max = int.parse(range[2]!);
    final want = (v.clamp(0, 1) * max).round();
    // Set, then read back: only the level the phone reports counts. The phone applies it a
    // moment after the command returns (owner's phone, Dec 10), so it is read after a short wait, and
    // once more if needed.
    var out = await shell('cmd media_session volume --stream 3 --set $want >/dev/null 2>&1; sleep 0.4; cmd media_session volume --stream 3 --get');
    bool took(String? o) {
      final now = o == null ? null : int.tryParse(RegExp(r'volume is (\d+) in').firstMatch(o)?[1] ?? '');
      return now != null && (now - want).abs() <= 1;
    }
    if (took(out)) return true;
    out = await shell('sleep 0.8; cmd media_session volume --stream 3 --get');
    if (took(out)) return true;
    throw StateError('I asked Android to change the volume, but I could not confirm the level.');
  }
}
