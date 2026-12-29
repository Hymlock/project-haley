// The RedMagic's fan and performance mode (#2367). Android has no common way to set them, and the
// maker's own stored value is never guessed: one this phone has shown her (HaleyLearnedSettings) is
// set directly, and otherwise she opens the maker's game panel, where both are.
import 'package:flutter/services.dart';

import 'haley_learned_settings.dart';
import 'haley_setting_routes.dart';
import 'haley_skill_phone.dart';
import 'settings_service.dart';
import 'smart_home_service.dart';

final class HaleyRedMagicRoute {
  HaleyRedMagicRoute({this.learned, this.set});
  final Future<List<LearnedSetting>> Function(bool Function(String label) match)? learned;
  final Future<SettingSet> Function(String name, String value)? set;

  static const _phone = MethodChannel('haley/voice_apps');
  static const _what = r"(?:the |my )?(?:phone'?s? )?(?:(?:cooling )?fan|performance (?:mode|profile))";
  static final _ask = RegExp(r'^(?:please )?(?:(?:turn|switch|set|put) ' '$_what' r' (?:up|down|on|off|faster|slower|higher|lower)'
      r'|(?:turn|switch) (?:up|down|on|off) ' '$_what' r'|performance (?:mode|profile)|fan speed)$');

  bool wants(String said) => _ask.hasMatch(said.trim().toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r'[.!?]+$'), ''));

  Future<String?> _call(String method) async {
    try {
      return await _phone.invokeMethod<String>(method);
    } on Object {
      return null;
    }
  }

  Future<String?> answer(String said) async {
    final t = said.toLowerCase(), fan = t.contains('fan'), what = fan ? 'fan' : 'performance mode';
    final off = RegExp(r'\boff\b').hasMatch(t), on = RegExp(r'\bon\b').hasMatch(t);
    final mine = RegExp(r'nubia|red ?magic', caseSensitive: false).hasMatch(await _call('maker') ?? '');
    // "Turn on the fan", with no word of the phone, is the one in the house where there is one.
    if (fan && (on || off) && !RegExp(r'phone|cooling').hasMatch(t) && (!mine || SmartHomeService.instance.configured && SettingsService.instance.homeAssistantToken.isNotEmpty)) return null;
    if (!mine) return 'This phone has no $what I can set.';
    if (on || off) {
      final bridge = HaleySkillPhone.settingBridge;
      final word = RegExp(fan ? r'\bfan\b' : r'\bperformance\b', caseSensitive: false);
      final row = (await (learned ?? bridge.learned.named)(word.hasMatch)).firstOrNull;
      if (row != null) {
        final value = on ? row.on! : (row.on == row.a ? row.b : row.a);
        final r = await (set ?? (n, v) => bridge.set(n, v, locked: HaleySkillPhone.lockedNow()))('learned:${row.id}', value);
        if (r == SettingSet.done) return 'The $what is ${on ? 'on' : 'off'}.';
      }
    }
    final panel = await _call('gamePanel');
    return panel == null
        ? 'I cannot set the $what directly on this phone yet, and its game panel did not open.'
        : 'I cannot set the $what directly on this phone yet, so I opened $panel, where it is.';
  }
}
