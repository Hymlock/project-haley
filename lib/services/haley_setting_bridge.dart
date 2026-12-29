import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_learned_settings.dart';
import 'haley_setting_routes.dart';
import 'haley_undo.dart';

// One door for skills to the direct setting routes: the reviewed list ("route:wifi") and the
// ones learned on this phone ("learned:system/reading_mode"). Only routes proven here, on the
// build the phone runs now, are ever read or set through it.

class HaleySettingBridge {
  HaleySettingBridge({required SettingSend send, int Function()? clockMs})
      : routes = HaleySettingRoutes(send: send, clockMs: clockMs)..live = open,
        learned = HaleyLearnedSettings(send: send, clockMs: clockMs)..live = open;

  final HaleySettingRoutes routes;
  final HaleyLearnedSettings learned;

  static const _route = 'route:', _learned = 'learned:';

  /// The one gate in front of everything here: testing a route, learning one, reading routes
  /// into a demonstration or a goal, and setting by a route. On unless the owner turned it off
  /// (the owner, Dec 12: automatic by default). With it off no command of this feature is ever
  /// sent, whatever proofs or learned rows are stored.
  static const gateKey = 'haley_direct_setting_routes';

  /// Whether this build contains the feature at all. A build made without
  /// `--dart-define=HALEY_DIRECT_SETTING_ROUTES=true` has it forced off: the owner's switch
  /// is not shown and the gate cannot be opened, whatever is stored on the phone.
  static const bool _built = bool.fromEnvironment('HALEY_DIRECT_SETTING_ROUTES');

  /// Tests stand in for a build that contains the feature.
  @visibleForTesting
  static bool? builtForTest;

  static bool get built => builtForTest ?? _built;

  static Future<bool> open() async {
    if (!built) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getBool(gateKey) ?? true;
    } on Object {
      return false;
    }
  }

  /// True for a setting name that belongs to a direct route (and to nothing else).
  static bool mine(String name) => name.startsWith(_route) || name.startsWith(_learned);

  /// True when the reviewed list already has a row that reads this very stored value.
  static bool reviewed(SettingKey key) =>
      HaleySettingRoutes.rows.any((r) => r.read == 'settings get ${key.table} ${key.name}');

  /// What every usable route reads now, by its name, with the words the owner knows it by.
  /// A route that cannot be read is left out: an unread setting is never called changed.
  Future<({Map<String, Object> values, Map<String, String> labels})> readings() async {
    final values = <String, Object>{}, labels = <String, String>{};
    if (!await open()) return (values: values, labels: labels);
    // Every row on the built-in list is read, proven here or not: reading changes nothing,
    // and a row is proven by its first use (HaleySettingRoutes.use).
    for (final id in [for (final r in HaleySettingRoutes.rows) r.id]) {
      final v = await routes.read(id);
      if (v == null) continue;
      values['$_route$id'] = v;
      labels['$_route$id'] = HaleySettingRoutes.row(id)!.label;
    }
    if (await HaleyLearnedSettings.on()) {
      for (final s in await learned.all()) {
        final v = await learned.read(s.id);
        if (v == null) continue;
        values['$_learned${s.id}'] = v;
        labels['$_learned${s.id}'] = s.label;
      }
    }
    return (values: values, labels: labels);
  }

  Future<Object?> read(String name) async {
    if (!await open()) return null;
    if (name.startsWith(_route)) {
      final id = name.substring(_route.length);
      return routes.read(id);
    }
    if (name.startsWith(_learned)) return learned.read(name.substring(_learned.length));
    return null;
  }

  /// Settings a stranger near a locked phone must not be able to change by voice: airplane mode, mobile data, NFC,
  /// location, and anything learned here (a stored value whose meaning Haley does not know).
  /// Wi-Fi and Bluetooth work locked (owner, Dec 13). The rest (dark theme, brightness, rotation,
  /// Do Not Disturb and the like) is harmless and easily put back.
  static bool needsUnlock(String name) =>
      name.startsWith(_learned) ||
      const {'airplane_mode', 'mobile_data', 'location', 'nfc'}.contains(name.replaceFirst(_route, ''));

  /// [locked] is asked as the last thing before the command: with the phone locked, a setting
  /// that [needsUnlock] is not sent.
  /// What it was before is left for "undo" (HaleyUndo), once the phone's own read shows the change.
  Future<SettingSet> set(String name, Object value, {bool Function()? locked}) async {
    final was = await read(name);
    final r = await _set(name, value, locked: locked);
    if (r == SettingSet.done && was != null && was != value) HaleyUndo.instance.did(() => _back(name, was, value));
    return r;
  }

  /// The first real use of something learned: [HaleyLearnedSettings.trial] behind the same gate,
  /// lock and undo as every other change here.
  Future<SettingSet> trial(LearnedSetting row, String value,
      {required Future<bool> Function() shows, required String onValue, String? label, String? screen, bool Function()? locked}) async {
    if (!await open()) return SettingSet.notSent;
    final r = await learned.trial(row, value,
        shows: shows, onValue: onValue, label: label, screen: screen, allowed: locked == null ? null : () async => !locked());
    if (r == SettingSet.done) {
      final was = value == row.a ? row.b : row.a;
      HaleyUndo.instance.did(() => _back('$_learned${row.id}', was, value));
    }
    return r;
  }

  /// [name] at [to] again, if it is still [from]. The lock is checked where undo is
  /// asked and again as it is sent (HaleyUndoChannel), not by the turn that made the change.
  Future<Undone> _back(String name, Object to, Object from) async {
    final now = await read(name);
    if (now == null) return const Undone.failed('I cannot read that setting right now, so I left it.');
    if (now != from) return const Undone.gone('That setting has been changed since, so I left it.');
    return switch (await _set(name, to)) {
      SettingSet.done => Undone.done('That setting is back how it was.', redo: () => _back(name, from, to)),
      SettingSet.unknown => const Undone.failed('I sent it, but could not see whether the setting went back. Say undo and I will look again.'),
      _ => const Undone.failed('I could not put that setting back.'),
    };
  }

  Future<SettingSet> _set(String name, Object value, {bool Function()? locked}) async {
    if (!await open()) return SettingSet.notSent;
    final allowed = locked == null || !needsUnlock(name) ? null : () async => !locked();
    if (name.startsWith(_route)) return routes.use(name.substring(_route.length), value, allowed: allowed);
    if (name.startsWith(_learned) && value is String) {
      return learned.set(name.substring(_learned.length), value, allowed: allowed);
    }
    return SettingSet.notSent;
  }
}
