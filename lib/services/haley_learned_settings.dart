import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'haley_setting_bridge.dart';
import 'haley_setting_routes.dart';

// Faster routes Haley learns on the phone by herself, for switches that are not on the reviewed
// list (haley_setting_routes.dart). The owner, Dec 12 2026: automatic, with "just the switch".
//
// How one is learned (haley_switch_watch.dart does the tapping and the looking): when a switch
// is flipped on the normal Settings screen, the stored values that moved with it are noted. The
// next time, if exactly one is left, it is written in place of the tap and the switch on the
// screen has to follow. Haley never makes up a name or a value: she only ever writes one of the
// two values she saw the phone write. If the switch does not follow, the value goes back and is
// never tried again for that switch on that build.
//
// The risk the owner accepted: on some phone the value that moved may belong to something other
// than the switch that was seen, and putting it back may not undo everything. Hence families of
// settings that are never learned at all, and a Remove button for every learned route.

/// One stored value: its table (system, secure or global) and its name.
typedef SettingKey = ({String table, String name});

class LearnedSetting {
  LearnedSetting({
    required this.label,
    required this.table,
    required this.name,
    required this.a,
    required this.b,
    required this.build,
    this.proven = false,
    this.screenOnly = false,
    this.at = 0,
    this.screen = '',
    this.on,
  });

  /// The switch's own name on the screen ("Reading mode"), and the title of that screen when it
  /// could be read.
  String label, screen;

  /// Which of the two values the switch shows as on; null until the switch itself was read.
  String? on;
  String? get off => on == null ? null : (on == a ? b : a);
  final String table, name;

  /// The two values the phone itself wrote: [a] before the flip that was seen, [b] after it.
  final String a, b;

  /// The build of the phone it was learned on. On any other build it is not used.
  final String build;

  /// It was written once and the switch on the screen followed.
  bool proven;

  /// It did not follow, or stopped working: not used or tried again for this switch on this build.
  bool screenOnly;
  int at;

  String get id => '$table/$name';

  bool same(LearnedSetting o) => id == o.id && build == o.build && a == o.a && b == o.b && at == o.at;

  Map<String, Object?> toJson() => {
        'label': label,
        'table': table,
        'name': name,
        'a': a,
        'b': b,
        'build': build,
        if (proven) 'proven': true,
        if (screenOnly) 'screenOnly': true,
        if (screen.isNotEmpty) 'screen': screen,
        if (on != null) 'on': on,
        'at': at,
      };

  static LearnedSetting? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = [j['label'], j['table'], j['name'], j['a'], j['b'], j['build']];
    if (s.any((v) => v is! String)) return null;
    // What is kept is text, and text is not trusted on its way to the shell: a row that
    // could not have been learned by the rules is not a row.
    if (!HaleyLearnedSettings.learnable(j['table'] as String, j['name'] as String, j['a'] as String, j['b'] as String)) return null;
    final build = j['build'] as String;
    if (build.isEmpty || build.contains('\n')) return null;
    return LearnedSetting(
      label: j['label'] as String,
      table: j['table'] as String,
      name: j['name'] as String,
      a: j['a'] as String,
      b: j['b'] as String,
      build: j['build'] as String,
      proven: j['proven'] == true,
      screenOnly: j['screenOnly'] == true,
      at: j['at'] is int ? j['at'] as int : 0,
      screen: j['screen'] is String ? j['screen'] as String : '',
      on: j['on'] == j['a'] || j['on'] == j['b'] ? j['on'] as String : null,
    );
  }
}

/// A change made the fast way: what it was and what it is now.
typedef LearnedChange = ({LearnedSetting row, String was, String value, int at});

class HaleyLearnedSettings {
  HaleyLearnedSettings({required SettingSend send, int Function()? clockMs})
      : _send = send,
        _clockMs = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final SettingSend _send;
  final int Function() _clockMs;

  /// The owner's switch. On unless the owner turned it off.
  static const switchKey = 'haley_learn_settings';
  static const _storeKey = 'haley_learned_settings_v1';
  static const tables = ['system', 'secure', 'global'];

  /// What the switch does, in plain words.
  static const warning =
      'When you or I flip a switch in Settings, I notice which stored value changed with it. The next time you ask me for it I try that value in place of the '
      'tap and check that the switch followed. From then on it takes one quick command, and I use the screen again if it ever stops working. '
      'I only write values I saw the phone write, and I never learn network, lock, security, privacy or developer settings. '
      'On some phones a stored value can belong to something else as well, and putting it back may not undo everything. '
      'You can remove anything I learned in Skills.';

  /// On unless the owner turned this, or direct setting routes as a whole, off.
  static Future<bool> on() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getBool(switchKey) ?? true) && (prefs.getBool(HaleySettingBridge.gateKey) ?? true);
  }

  static final _name = RegExp(r'^[A-Za-z][A-Za-z0-9_.]{0,79}$');

  /// A short plain value: a number or one word. Lists, paths, component names, JSON and
  /// anything with a space or punctuation is not a switch position.
  static final _value = RegExp(r'^-?[A-Za-z0-9_.]{1,24}$');

  /// Families that are never learned, whatever the owner allows: the damage there is real
  /// (losing the connection, the lock, the protection of the phone) or the value is a list
  /// that other apps own. These stay with the reviewed list or the screen.
  static final _blocked = RegExp(
      r'(wifi|wlan|bluetooth|(^|_)bt(_|$)|airplane|mobile_data|data_roaming|roaming|(^|_)nfc|cell|radio|network|tether|hotspot|vpn|(^|_)sim(_|$)|euicc|'
      r'carrier|telephony|(^|_)sms|(^|_)mms|(^|_)call|emergency|'
      r'lock|password|pattern|(^|_)pin(_|$)|credential|biometric|fingerprint|face_|trust|keyguard|encrypt|'
      r'admin|device_owner|provision|setup_wizard|user_setup|policy|restrict|managed|'
      r'adb|development|debug|(^|_)usb|oem_unlock|verifier|install|unknown_sources|package|permission|'
      r'accessibility|enabled_notification|notification_listener|input_method|default_input|autofill|assist|voice_interaction|'
      r'timeout|location|gps|backup|account|sync|(^|_)android_id|bug_report|boot|ota|update|'
      r'dns|proxy|http|captive|private|privacy|redact|sensitive|sensor|camera|(^|_)mic(_|$)|microphone|clipboard|screen_capture|'
      r'auth|recovery|attest|safety|(^|_)sos|consent|secure|protect|allow)',
      caseSensitive: false);

  static bool blocked(String name) => _blocked.hasMatch(name);

  /// Everything a row must be to be learned, kept or used: one of the three tables, a plain
  /// name outside the blocked families, two different plain values.
  static bool learnable(String table, String name, String a, String b) =>
      tables.contains(table) && _name.hasMatch(name) && !blocked(name) && _value.hasMatch(a) && _value.hasMatch(b) && a != b;

  String? _build;
  Future<String?> _fingerprint() async {
    final have = _build;
    if (have != null) return have;
    final r = await _send('getprop ro.build.fingerprint');
    final out = r.out?.trim() ?? '';
    return out.isEmpty || out.contains('\n') ? null : _build = out;
  }

  // ---- what is kept ----

  Future<List<LearnedSetting>> all() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final j = jsonDecode(prefs.getString(_storeKey) ?? '[]');
      return [for (final e in j as List) if (LearnedSetting.fromJson(e) case final s?) s];
    } on Object {
      return [];
    }
  }

  /// One change to the store at a time, each on the list as it is then. False when the phone
  /// did not keep it: nothing is then claimed learned, proven or deleted.
  Future<bool> _edit(void Function(List<LearnedSetting> list) change) {
    final done = _edits.then((_) async {
      final list = await all();
      change(list);
      try {
        return await (await SharedPreferences.getInstance()).setString(_storeKey, jsonEncode([for (final s in list) s.toJson()]));
      } on Object {
        return false;
      }
    });
    _edits = done.then((_) {});
    return done;
  }

  Future<void> _edits = Future<void>.value();

  /// Changes a row that is still there. A row the owner deleted meanwhile is not brought back.
  Future<bool> _update(LearnedSetting s, void Function(LearnedSetting row) change) async {
    var found = false;
    final label = s.label;
    final kept = await _edit((list) {
      for (final row in list) {
        if (row.same(s) && row.label == label) {
          change(row);
          found = true;
        }
      }
    });
    return kept && found;
  }

  /// The owner's delete button. False when the phone did not keep the deletion.
  Future<bool> forget(String id) => _edit((list) => list.removeWhere((e) => e.id == id));

  Future<LearnedSetting?> _usable(String id) async {
    if (!await on()) return null;
    final rows = [for (final s in await all()) if (s.id == id && s.proven && !s.screenOnly) s];
    if (rows.isEmpty) return null;
    final build = await _fingerprint();
    return rows.where((s) => s.build == build).firstOrNull;
  }

  // ---- noticing what moves with a switch ----

  /// The three tables as they are now, or null when the shell did not give all of them.
  /// Held in memory for one tap only; never stored, logged or sent anywhere.
  Future<Map<String, String>?> look() async {
    final seen = <String, String>{};
    for (final t in tables) {
      if (!await on()) return null;
      final r = await _send('settings list $t');
      final out = r.out;
      if (!r.sent || out == null) return null;
      for (final line in const LineSplitter().convert(out)) {
        final i = line.indexOf('=');
        if (i > 0) seen['$t/${line.substring(0, i)}'] = line.substring(i + 1);
      }
    }
    return seen.isEmpty ? null : seen;
  }

  static String _flat(String s) => s.toLowerCase().trim();

  /// Everything noted for one switch on this build: candidates, the proven way, and values that
  /// did not work. Null when learning is off or the build cannot be told.
  Future<List<LearnedSetting>?> forSwitch(String label, String screen) async {
    if (!await on()) return null;
    final build = await _fingerprint();
    if (build == null) return null;
    return [
      for (final s in await all())
        if (s.build == build && _flat(s.label) == _flat(label) && (s.screen.isEmpty || screen.isEmpty || _flat(s.screen) == _flat(screen))) s,
    ];
  }

  /// A long number is a clock or a counter, not the position of a switch.
  static final _clockLike = RegExp(r'^-?\d{5,}$');

  static List<({String table, String name, String a, String b})> _moved(Map<String, String> before, Map<String, String> after) => [
        for (final e in before.entries)
          if (after[e.key] case final now? when now != e.value)
            if (e.key.indexOf('/') case final i)
              (table: e.key.substring(0, i), name: e.key.substring(i + 1), a: e.value, b: now),
      ];

  /// The first flip seen of a switch: the values that moved with it are kept as candidates.
  /// [wasOn] is what the switch showed before. Returns how many were kept.
  Future<int> note(String label, String screen, Map<String, String> before, Map<String, String> after, {bool? wasOn}) async {
    final build = await _fingerprint();
    if (build == null || !await on()) return 0;
    final moved = [
      for (final m in _moved(before, after))
        if (learnable(m.table, m.name, m.a, m.b) &&
            !_clockLike.hasMatch(m.a) && !_clockLike.hasMatch(m.b) &&
            !HaleySettingBridge.reviewed((table: m.table, name: m.name)))
          m,
    ];
    if (moved.isEmpty) return 0;
    final at = _clockMs();
    final kept = await _edit((list) => list.addAll([
          for (final m in moved)
            LearnedSetting(label: label.trim(), screen: screen, table: m.table, name: m.name, a: m.a, b: m.b, build: build, at: at,
                on: wasOn == null ? null : (wasOn ? m.a : m.b)),
        ]));
    return kept ? moved.length : 0;
  }

  /// A later flip of the same switch: only candidates that moved with it again, between the same
  /// two values, are still candidates. Returns how many are left.
  Future<int> narrow(List<LearnedSetting> rows, Map<String, String> before, Map<String, String> after) async {
    final left = [
      for (final r in rows)
        if ((before[r.id] == r.a && after[r.id] == r.b) || (before[r.id] == r.b && after[r.id] == r.a)) r,
    ];
    await _edit((list) => list.removeWhere((e) => rows.any((r) => r.same(e) && r.label == e.label) && !left.any((r) => r.same(e))));
    return left.length;
  }

  // ---- reading and writing ----

  Future<String?> stored(LearnedSetting s) async {
    final r = await _send('settings get ${s.table} ${s.name}');
    final out = r.out?.trim();
    return !r.sent || out == null || out.isEmpty || out == 'null' ? null : out;
  }

  /// Whether the last write was answered at all: one that was not may still land.
  bool _answered = false;

  Future<SettingSet> _write(LearnedSetting s, String value) async {
    // Only ever one of the two values the phone was seen to write.
    if (value != s.a && value != s.b) return SettingSet.notSent;
    final r = await _send('settings put ${s.table} ${s.name} $value');
    if (!r.sent) return SettingSet.notSent;
    final out = r.out;
    _answered = out != null;
    // A plain "no" from the phone is a refusal: nothing happened.
    if (out != null && RegExp(r'\b(?:Error|Exception|denied|not found)\b').hasMatch(out)) return SettingSet.refused;
    for (var i = 0; i < 3; i++) {
      if (i > 0) await Future<void>.delayed(settle);
      if (await stored(s) == value) return SettingSet.done;
      if (out == null) break;
    }
    return SettingSet.unknown;
  }

  /// How long to wait between reads after a write that does not show yet.
  Duration settle = const Duration(milliseconds: 700);

  /// This value is not a way for this switch on this build: never tried or used again.
  Future<void> drop(LearnedSetting s) => _update(s, (row) => row
    ..proven = false
    ..screenOnly = true);

  // ---- the first real use: proven by the switch itself ----

  /// Writes [value] in place of a tap. [shows] says whether the switch on the screen followed.
  ///  * done: it followed; the way is proven and used from now on.
  ///  * refused: it did not; the value is back and is never tried again. The caller taps.
  ///  * notSent: nothing was written.
  ///  * unknown: never answered, or it could not be put back. The caller does not tap on top.
  /// [onValue] is the value that means on, [label] and [screen] the switch as it is shown.
  Future<SettingSet> trial(LearnedSetting s, String value,
      {required Future<bool> Function() shows, required String onValue, String? label, String? screen, Future<bool> Function()? allowed}) async {
    final was = await stored(s);
    if (was == null || was == value || (was != s.a && was != s.b)) return SettingSet.notSent;
    if (!await on() || !await live() || (allowed != null && !await allowed())) return SettingSet.notSent;
    final sent = await _write(s, value);
    if (sent == SettingSet.notSent) return sent;
    if (sent == SettingSet.refused) {
      await drop(s);
      return sent;
    }
    var followed = false;
    try {
      followed = await shows();
    } on Object {
      // Not seen to follow.
    }
    final now = await stored(s);
    if (followed && now == value) {
      final kept = await _update(s, (row) => row
        ..proven = true
        ..on = onValue
        ..label = label ?? row.label
        ..screen = screen ?? row.screen
        ..at = _clockMs());
      if (kept) {
        final row = (await all()).where((r) => r.id == s.id && r.proven).firstOrNull ?? s;
        _lastSet = (row: row, was: was, value: value, at: _clockMs());
        _news = 'I found a faster way for ${_flat(row.label)}. I\'ll use it from now on.';
      }
      return SettingSet.done;
    }
    await drop(s);
    // Only ever put back over the test value itself, never over a change made meanwhile.
    if (now == value) {
      if (await _write(s, was) != SettingSet.done) {
        _news = 'I tried a faster way for ${_flat(label ?? s.label)} and could not put its stored value back. Please look at that switch.';
        return SettingSet.unknown;
      }
      return SettingSet.refused;
    }
    return now == null || (sent == SettingSet.unknown && now == was && !_answered) ? SettingSet.unknown : SettingSet.refused;
  }

  // ---- use ----

  /// Asked as the last thing before a use writes: is the feature still switched on? The
  /// bridge sets it.
  Future<bool> Function() live = () async => true;

  String? _news;

  /// What the owner should hear once about a route: found, or stopped working. Null after that.
  String? takeNews() {
    final n = _news;
    _news = null;
    return n;
  }

  LearnedChange? _lastSet;

  /// The last change made the fast way, for "that didn't work" right after it.
  LearnedChange? get lastSet => switch (_lastSet) {
        final l? when _clockMs() - l.at < 120000 => l,
        _ => null,
      };
  void forgetLast() => _lastSet = null;

  /// The proven ways whose switch name [match] accepts, on this build.
  Future<List<LearnedSetting>> named(bool Function(String label) match) async {
    if (!await on()) return const [];
    final rows = [for (final s in await all()) if (s.proven && !s.screenOnly && s.on != null && match(s.label)) s];
    if (rows.isEmpty) return rows;
    final build = await _fingerprint();
    return [for (final s in rows) if (s.build == build) s];
  }

  /// Sets a learned switch to one of its two values. Nothing is sent unless the owner's
  /// switch is on and the route was proven on this build; done only when the phone reads back
  /// that value. A write the phone took that changed nothing is a way that stopped working: it is
  /// dropped, and refused tells the caller to use the screen.
  Future<SettingSet> set(String id, String value, {Future<bool> Function()? allowed}) async {
    final s = await _usable(id);
    if (s == null) return SettingSet.notSent;
    final was = await stored(s);
    if (was == value) return SettingSet.done;
    if (!await live() || (allowed != null && !await allowed())) return SettingSet.notSent;
    final r = await _write(s, value);
    if (r == SettingSet.done && was != null) _lastSet = (row: s, was: was, value: value, at: _clockMs());
    if (r == SettingSet.unknown && _answered && was != null && await stored(s) == was) {
      await drop(s);
      _news = 'The fast way for ${_flat(s.label)} stopped working, so I used the screen.';
      return SettingSet.refused;
    }
    return r;
  }

  /// The value now, when the route may be used here.
  Future<String?> read(String id) async {
    final s = await _usable(id);
    return s == null ? null : stored(s);
  }
}
