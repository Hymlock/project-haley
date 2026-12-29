import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/haley_sealed_prefs.dart';

import '../services/haley_setting_bridge.dart';
import '../services/haley_setting_routes.dart';
import '../services/haley_skill_phone.dart';

/// Fixed Android setting effects allowed in explicitly approved workflows.
enum StudioDeviceSetting {
  batterySaver('tool.battery_saver_on', 'battery_saver', true, 'Battery saver'),
  wifiOn('tool.wifi_on', 'wifi', true, 'Wi-Fi'),
  wifiOff('tool.wifi_off', 'wifi', false, 'Wi-Fi');

  const StudioDeviceSetting(this.nodeType, this.route, this.value, this.label);
  final String nodeType;
  final String route;
  final bool value;
  final String label;
}

/// A sealed, checked setting effect. Event text never becomes a request, and a
/// background workflow never opens Settings or performs an unattended proof.
abstract final class StudioDeviceSettings {
  @visibleForTesting
  static HaleySettingRoutes? routesForTest;
  static HaleySettingRoutes get _routes => routesForTest ?? HaleySkillPhone.settingBridge.routes;

  static Future<bool> available(StudioDeviceSetting setting) async =>
      await HaleySettingBridge.open() && await _routes.proven(setting.route);

  static final _liveApproval = Object();
  // Keep the original key so an unchanged Battery Saver workflow stays approved.
  static String _key(String title) =>
      'studio_battery_saver_approval.${sha256.convert(utf8.encode(title))}';
  static String _fingerprint(String wire) => sha256.convert(utf8.encode(wire)).toString();

  /// This device's approved, byte-exact graph, not a field in a portable graph.
  static Future<bool> record(SharedPreferences prefs, String title, String wire) =>
      HaleySealedPrefs.write(prefs, _key(title), _fingerprint(wire));

  static Future<void> revoke(SharedPreferences prefs, String title) async {
    await prefs.remove(_key(title));
  }

  static Future<bool> matches(SharedPreferences prefs, String title, String wire) async =>
      await HaleySealedPrefs.read(prefs, _key(title)) == _fingerprint(wire);

  /// [still] is checked again immediately before a possible change. Any
  /// editor run or imported graph without local approval carries no permit.
  static Future<T> withWorkflow<T>(Future<T> Function() run, {Future<bool> Function()? still}) =>
      runZoned(run, zoneValues: {_liveApproval: still});

  static Future<bool> approvedHere() async {
    final approved = Zone.current[_liveApproval];
    return approved is Future<bool> Function() && await approved();
  }

  static Future<SettingSet> apply(StudioDeviceSetting setting) async {
    final approved = Zone.current[_liveApproval];
    if (approved is! Future<bool> Function() || !await approved() || !await available(setting) || !await approved()) {
      return SettingSet.notSent;
    }
    // Read first: an unreadable state is not authority to try again.
    final before = await _routes.read(setting.route);
    if (before == null) return SettingSet.notSent;
    if (before == setting.value) {
      return await HaleySettingBridge.open() && await approved() ? SettingSet.done : SettingSet.notSent;
    }
    // set, not use: never establish a proof or try a fallback during a workflow.
    return _routes.set(setting.route, setting.value,
        allowed: () async => await HaleySettingBridge.open() && await approved());
  }
}
