import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// The reviewed list of phone settings Haley may set by a direct command instead of tapping
// through Settings. This is the one place such a command can come from: a fixed template per
// setting, the values it accepts, and how the result is read back from the phone.
//
// Every row ships unproven. A row is proven for one phone and one Android build by its
// first use ([HaleySettingRoutes.use], the owner's decision: automatic): the phone's own read
// has to show another value before the command and the asked-for value after it. A refusal
// or a result that cannot be read proves nothing, and Haley uses the screen or stops. The
// owner can also ask for a watched there-and-back test ([HaleySettingRoutes.prove]). For
// every setting that is not in this list Haley uses the screen as before. There is no way to
// write a setting that is not a row here.

/// One value a setting can take, as the owner says it and as the phone reads it.
typedef SettingValue = Object; // bool (on/off), int (a level or a number of seconds), String (a named choice)

class SettingRoute {
  const SettingRoute({
    required this.id,
    required this.label,
    required this.command,
    required this.read,
    required this.parse,
    required this.probe,
    required this.disrupts,
    this.dropsShell = false,
    this.accepts,
  });

  /// Stable name used in saved skills ("wifi", "screen_timeout").
  final String id;

  /// What the owner calls it.
  final String label;

  /// The command that sets it to [value]; null when the value is not one this row accepts.
  /// Built from fixed text and a checked number or flag only.
  final String? Function(SettingValue value) command;

  /// The command that reads the state back from the phone.
  final String read;

  /// The value in what [read] printed; null when the output is not a clear reading.
  final SettingValue? Function(String out) parse;

  /// Two different values the proof may switch between, given the value now: the other one,
  /// then the first again. Null when there is nothing safe to switch to from here.
  final SettingValue? Function(SettingValue now) probe;

  /// What changing it can interrupt, said to the owner before the proof.
  final String disrupts;

  /// Changing it can cut the shell's own link (it runs over Wi-Fi): the outcome may then be
  /// unknown, and unknown stops.
  final bool dropsShell;

  /// Extra check of a value beyond its type; null when the type is enough.
  final bool Function(SettingValue value)? accepts;
}

/// Where a row stands on this phone.
class SettingProof {
  const SettingProof({required this.build, required this.at, required this.watched});

  /// The Android build it was proven on; another build makes it dormant again.
  final String build;
  final int at;

  /// The owner said they saw it change, as well as the phone's own read.
  final bool watched;

  Map<String, Object?> toJson() => {'build': build, 'at': at, 'watched': watched};
  static SettingProof? fromJson(Object? j) => j is Map && j['build'] is String
      ? SettingProof(build: j['build'] as String, at: (j['at'] as num?)?.toInt() ?? 0, watched: j['watched'] == true)
      : null;
}

enum SettingSet {
  /// The row is not proven on this phone and build, the value is not accepted, or no shell.
  /// Nothing was sent.
  notSent,

  /// The phone's own read shows the value asked for.
  done,

  /// The phone answered and the read shows another value.
  refused,

  /// Sent, and no clear reading came back: it may still take effect.
  unknown,
}

/// Sends one shell command: `sent` false when nothing ran, a null `out` when it ran unanswered.
typedef SettingSend = Future<({String? out, bool sent})> Function(String command);

class HaleySettingRoutes {
  HaleySettingRoutes({required SettingSend send, int Function()? clockMs})
      : _send = send,
        _clock = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final SettingSend _send;
  final int Function() _clock;

  static const _proofsKey = 'haley_setting_routes_proven_v1';

  // ---- the rows ---------------------------------------------------------------------------

  static String? _flag(SettingValue v, String on, String off) => v is bool ? (v ? on : off) : null;
  static SettingValue? _oneOf(String out, Set<String> on, Set<String> off) {
    final t = out.trim();
    return on.contains(t) ? true : off.contains(t) ? false : null;
  }

  static SettingValue? _flip(SettingValue now) => now is bool ? !now : null;
  static int? _int(String out) => int.tryParse(out.trim());

  /// A level from 0 to [max] printed by `cmd media_session volume --get` ("volume is 7 in range [0..15]").
  static SettingValue? _volume(String out) => int.tryParse(RegExp(r'volume is (\d+) in range').firstMatch(out)?[1] ?? '');
  static SettingRoute _stream(String id, String label, int stream) => SettingRoute(
        id: id,
        label: label,
        command: (v) => v is int && v >= 0 && v <= 150 ? 'cmd media_session volume --stream $stream --set $v' : null,
        read: 'cmd media_session volume --stream $stream --get',
        parse: _volume,
        // One step down and back up; from silence, one step up and back.
        probe: (now) => now is int ? (now > 0 ? now - 1 : 1) : null,
        disrupts: 'the $label for a moment',
      );

  static const _timeouts = {15, 30, 60, 120, 300, 600, 1800};

  static final List<SettingRoute> rows = List.unmodifiable([
    SettingRoute(
      id: 'wifi',
      label: 'Wi-Fi',
      command: (v) => _flag(v, 'cmd wifi set-wifi-enabled enabled', 'cmd wifi set-wifi-enabled disabled'),
      read: 'cmd wifi status',
      parse: (out) => out.contains('Wifi is enabled') ? true : out.contains('Wifi is disabled') ? false : null,
      probe: _flip,
      disrupts: 'everything using Wi-Fi, and my own shell, which runs over Wi-Fi',
      dropsShell: true,
    ),
    SettingRoute(
      id: 'bluetooth',
      label: 'Bluetooth',
      command: (v) => _flag(v, 'cmd bluetooth_manager enable', 'cmd bluetooth_manager disable'),
      read: 'settings get global bluetooth_on',
      parse: (out) => _oneOf(out, const {'1', '2'}, const {'0'}),
      probe: _flip,
      disrupts: 'headphones, a car or a watch connected by Bluetooth',
    ),
    SettingRoute(
      id: 'airplane_mode',
      label: 'airplane mode',
      command: (v) => _flag(v, 'cmd connectivity airplane-mode enable', 'cmd connectivity airplane-mode disable'),
      read: 'cmd connectivity airplane-mode',
      parse: (out) => _oneOf(out, const {'enabled'}, const {'disabled'}),
      probe: _flip,
      disrupts: 'calls, mobile data, Wi-Fi and Bluetooth, and my own shell',
      dropsShell: true,
    ),
    SettingRoute(
      id: 'mobile_data',
      label: 'mobile data',
      command: (v) => _flag(v, 'svc data enable', 'svc data disable'),
      read: 'settings get global mobile_data',
      parse: (out) => _oneOf(out, const {'1'}, const {'0'}),
      probe: _flip,
      disrupts: 'anything using mobile data',
    ),
    SettingRoute(
      id: 'location',
      label: 'location',
      command: (v) => _flag(v, 'cmd location set-location-enabled true', 'cmd location set-location-enabled false'),
      read: 'cmd location is-location-enabled',
      parse: (out) => _oneOf(out, const {'true'}, const {'false'}),
      probe: _flip,
      disrupts: 'apps that are using your location',
    ),
    SettingRoute(
      id: 'nfc',
      label: 'NFC',
      command: (v) => _flag(v, 'svc nfc enable', 'svc nfc disable'),
      read: 'settings get secure nfc_on',
      parse: (out) => _oneOf(out, const {'1'}, const {'0'}),
      probe: _flip,
      disrupts: 'tap to pay while it is off',
    ),
    SettingRoute(
      id: 'battery_saver',
      label: 'battery saver',
      command: (v) => _flag(v, 'cmd power set-mode 1', 'cmd power set-mode 0'),
      read: 'settings get global low_power',
      parse: (out) => _oneOf(out, const {'1'}, const {'0'}),
      probe: _flip,
      disrupts: 'background work and screen brightness while it is on (it cannot be switched while charging)',
    ),
    SettingRoute(
      id: 'do_not_disturb',
      label: 'Do Not Disturb',
      command: (v) => _flag(v, 'cmd notification set_dnd on', 'cmd notification set_dnd off'),
      read: 'settings get global zen_mode',
      parse: (out) => _oneOf(out, const {'1', '2', '3'}, const {'0'}),
      probe: _flip,
      disrupts: 'calls and notifications that would ring while it is on',
    ),
    SettingRoute(
      id: 'auto_rotate',
      label: 'auto-rotate',
      command: (v) => _flag(v, 'settings put system accelerometer_rotation 1', 'settings put system accelerometer_rotation 0'),
      read: 'settings get system accelerometer_rotation',
      parse: (out) => _oneOf(out, const {'1'}, const {'0'}),
      probe: _flip,
      disrupts: 'nothing but the way the screen turns',
    ),
    SettingRoute(
      id: 'dark_theme',
      label: 'dark theme',
      command: (v) => _flag(v, 'cmd uimode night yes', 'cmd uimode night no'),
      read: 'cmd uimode night',
      parse: (out) => _oneOf(out.replaceFirst('Night mode:', ''), const {'yes'}, const {'no'}),
      probe: _flip,
      disrupts: 'nothing but the colours of the screen',
    ),
    SettingRoute(
      id: 'night_light',
      label: 'night light',
      command: (v) => _flag(v, 'settings put secure night_display_activated 1', 'settings put secure night_display_activated 0'),
      read: 'settings get secure night_display_activated',
      parse: (out) => _oneOf(out, const {'1'}, const {'0'}),
      probe: _flip,
      disrupts: 'nothing but the tint of the screen',
    ),
    SettingRoute(
      id: 'auto_brightness',
      label: 'automatic brightness',
      command: (v) => _flag(v, 'settings put system screen_brightness_mode 1', 'settings put system screen_brightness_mode 0'),
      read: 'settings get system screen_brightness_mode',
      parse: (out) => _oneOf(out, const {'1'}, const {'0'}),
      probe: _flip,
      disrupts: 'nothing but how bright the screen is',
    ),
    SettingRoute(
      id: 'brightness',
      label: 'screen brightness',
      // 1 to 255 as the phone stores it. Only meaningful with automatic brightness off.
      command: (v) => v is int && v >= 1 && v <= 255 ? 'settings put system screen_brightness $v' : null,
      read: 'settings get system screen_brightness',
      parse: _int,
      probe: (now) => now is int ? (now > 40 ? now - 20 : now + 20) : null,
      disrupts: 'nothing but how bright the screen is',
    ),
    SettingRoute(
      id: 'screen_timeout',
      label: 'screen timeout',
      // Seconds; only the lengths Android's own list offers.
      command: (v) => v is int && _timeouts.contains(v) ? 'settings put system screen_off_timeout ${v * 1000}' : null,
      read: 'settings get system screen_off_timeout',
      parse: (out) {
        final ms = _int(out);
        return ms == null || ms % 1000 != 0 ? null : ms ~/ 1000;
      },
      probe: (now) => now == 60 ? 120 : 60,
      disrupts: 'nothing but when the screen turns off',
      accepts: (v) => v is int && _timeouts.contains(v),
    ),
    SettingRoute(
      id: 'font_size',
      label: 'font size',
      // Per cent of the normal size, in the steps Android's own slider has.
      command: (v) => v is int && const {85, 100, 115, 130}.contains(v) ? 'settings put system font_scale ${v / 100}' : null,
      read: 'settings get system font_scale',
      parse: (out) {
        final scale = double.tryParse(out.trim());
        return scale == null ? null : (scale * 100).round();
      },
      probe: (now) => now == 100 ? 115 : 100,
      disrupts: 'the layout of what is on screen for a moment',
    ),
    _stream('media_volume', 'media volume', 3),
    _stream('ring_volume', 'ring volume', 2),
    _stream('alarm_volume', 'alarm volume', 4),
    _stream('notification_volume', 'notification volume', 5),
  ]);

  static SettingRoute? row(String id) {
    for (final r in rows) {
      if (r.id == id) return r;
    }
    return null;
  }

  // ---- proven or not, on this phone -------------------------------------------------------

  /// Asked as the last thing before a command that changes a setting is sent for a use (not
  /// for putting a test value back): is the feature still switched on? The bridge sets it.
  Future<bool> Function() live = () async => true;

  String? _build;

  /// The Android build of this phone, asked from the phone itself. Null with no shell.
  Future<String?> build() async {
    final have = _build;
    if (have != null) return have;
    final r = await _send('getprop ro.build.fingerprint');
    final out = r.out?.trim() ?? '';
    return out.isEmpty || out.contains('\n') ? null : _build = out;
  }

  Future<Map<String, SettingProof>> proofs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = prefs.getString(_proofsKey);
      if (raw == null) return {};
      final out = <String, SettingProof>{};
      for (final e in (jsonDecode(raw) as Map).entries) {
        final p = SettingProof.fromJson(e.value);
        if (p != null && row('${e.key}') != null) out['${e.key}'] = p;
      }
      return out;
    } on Object {
      return {};
    }
  }

  Future<void> _keep(Map<String, SettingProof> all) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_proofsKey, jsonEncode({for (final e in all.entries) e.key: e.value.toJson()}));
  }

  /// The row may be used now: it was proven on this phone, on the build it is running.
  Future<bool> proven(String id) async {
    final p = (await proofs())[id];
    if (p == null) return false;
    final now = await build();
    return now != null && now == p.build;
  }

  /// Switches a row off again (the owner removed it, or a later run disagreed with it).
  Future<void> forget(String id) async {
    final all = await proofs();
    if (all.remove(id) != null) await _keep(all);
  }

  // ---- reading and setting ----------------------------------------------------------------

  /// The value the phone reports now; null when it cannot be read.
  Future<SettingValue?> read(String id) async {
    final r = row(id);
    if (r == null) return null;
    final got = await _send(r.read);
    final out = got.out;
    return out == null ? null : r.parse(out);
  }

  /// Sets a proven row to [value] and reads it back. Only [SettingSet.done] means it is so.
  Future<SettingSet> set(String id, SettingValue value, {Future<bool> Function()? allowed}) async {
    if (!await proven(id) || !await live() || (allowed != null && !await allowed())) return SettingSet.notSent;
    return _set(row(id)!, value);
  }

  /// Sets a row to [value] whether or not it was proven here yet (the owner's decision:
  /// automatic, no test to sit through). An unproven row is proven by this very use: the
  /// phone's own read has to show another value first and [value] afterwards. Then it is
  /// kept as proven for this phone and build. A refusal or an unreadable result proves
  /// nothing and is passed on, so the caller uses the screen or stops.
  /// [allowed], when given, is asked together with [live] as the last thing before the
  /// command (may this caller change this setting right now, the phone being locked or not).
  Future<SettingSet> use(String id, SettingValue value, {Future<bool> Function()? allowed}) async {
    final r = row(id);
    if (r == null) return SettingSet.notSent;
    Future<bool> go() async => await live() && (allowed == null || await allowed());
    if (await proven(id)) return await go() ? _set(r, value) : SettingSet.notSent;
    final fingerprint = await build();
    if (fingerprint == null) return SettingSet.notSent;
    final before = await read(id);
    // Unreadable: there is nothing to check a first use against, so it is not sent blind.
    if (before == null) return SettingSet.notSent;
    if (before == value) return SettingSet.done;
    if (!await go()) return SettingSet.notSent;
    final got = await _set(r, value);
    if (got == SettingSet.done) {
      final all = await proofs();
      all[id] = SettingProof(build: fingerprint, at: _clock(), watched: false);
      await _keep(all);
    }
    return got;
  }

  Future<SettingSet> _set(SettingRoute r, SettingValue value) async {
    if (r.accepts?.call(value) == false) return SettingSet.notSent;
    final command = r.command(value);
    if (command == null) return SettingSet.notSent;
    final sent = await _send(command);
    if (!sent.sent) return SettingSet.notSent;
    // Answered or not, only the phone's own read counts. Radios take a moment.
    for (var i = 0; i < 4; i++) {
      final got = await _send(r.read);
      final now = got.out == null ? null : r.parse(got.out!);
      if (now == value) return SettingSet.done;
      // A plain "no" from the phone is a refusal: nothing happened. A command it took whose
      // result does not show is not: it may still be settling.
      if (i == 3) return sent.out != null && _refusal.hasMatch(sent.out!) ? SettingSet.refused : SettingSet.unknown;
      await Future<void>.delayed(settle);
    }
    return SettingSet.unknown;
  }

  static final _refusal = RegExp(r'\b(?:Error|Exception|denied|not found|Unknown command|Invalid|usage:)', caseSensitive: false);

  /// How long to wait between reads after a set.
  Duration settle = const Duration(milliseconds: 700);

  /// What Haley says before a proof, so the owner knows what will happen.
  static String ask(SettingRoute r) =>
      'I can set ${r.label} directly instead of tapping through Settings. To be sure it really works on this phone I would '
      'change it once and change it straight back, which can interrupt ${r.disrupts}. Want me to test that now?';

  /// The owner said yes to [ask]: change the setting to another value and back, with the
  /// phone's own read following both times. Only then is the row switched on for this phone
  /// and build. Any other ending leaves it off, with the first value put back where a command
  /// still gets through. Returns what to tell the owner.
  /// [allowed], when given, is asked at the last moment before the first change is sent
  /// (is Haley still open in front of the owner, is the feature still on): a no sends nothing.
  Future<({bool proven, String spoken})> prove(String id,
      {Future<bool> Function(String question)? watched, Future<bool> Function()? allowed}) async {
    final r = row(id);
    if (r == null) return (proven: false, spoken: 'That is not a setting I have a direct command for.');
    final fingerprint = await build();
    if (fingerprint == null) return (proven: false, spoken: "My shell isn't connected, so I can't test that now. Nothing was changed.");
    final before = await read(id);
    if (before == null) return (proven: false, spoken: 'I could not read ${r.label} from the phone, so I did not test it. Nothing was changed.');
    final other = r.probe(before);
    if (other == null || other == before || r.command(other) == null || r.command(before) == null) {
      return (proven: false, spoken: 'I could not find a safe value to test ${r.label} with. Nothing was changed.');
    }
    if (allowed != null && !await allowed()) {
      return (proven: false, spoken: 'I did not test ${r.label}: Haley has to be open in front of you on the unlocked phone for that. Nothing was changed.');
    }
    final there = await _set(r, other);
    if (there == SettingSet.notSent) return (proven: false, spoken: 'I could not send the test for ${r.label}. Nothing was changed.');
    if (there == SettingSet.unknown) {
      return (
        proven: false,
        spoken: 'I sent the change for ${r.label} and could not read the result, so I do not know whether it changed. '
            'Check it in Settings. I will keep using the screen for it.'
      );
    }
    if (there == SettingSet.refused) {
      return (proven: false, spoken: 'The phone did not take the direct command for ${r.label}, so nothing changed. I will keep using the screen for it.');
    }
    // It changed. The owner's own eyes add to the phone's read where they are asked for.
    bool? saw;
    try {
      saw = watched == null ? null : await watched('I changed ${r.label}. Did you see it change?');
    } on Object {
      saw = false;
    }
    // Put back only over the test value itself, never over what the owner set meanwhile.
    final now = await read(id);
    if (now != null && now != other && now != before) {
      return (proven: false, spoken: 'You changed ${r.label} yourself meanwhile, so I left it as you set it and did not finish the test. I will keep using the screen for it.');
    }
    final back = now == before ? SettingSet.done : now == null ? SettingSet.unknown : await _set(r, before);
    if (back != SettingSet.done) {
      return (
        proven: false,
        spoken: 'I changed ${r.label} for the test and could not confirm it is back as it was. Please check it in Settings. I will keep using the screen for it.'
      );
    }
    if (saw == false) {
      return (proven: false, spoken: 'The phone reported the change, but you did not see it, so I am not trusting that command. I put ${r.label} back as it was, and I will keep using the screen for it.');
    }
    final all = await proofs();
    all[id] = SettingProof(build: fingerprint, at: _clock(), watched: saw == true);
    await _keep(all);
    return (proven: true, spoken: 'That works. I put ${r.label} back as it was, and from now on I will set it directly.');
  }
}
