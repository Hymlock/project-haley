// Haley's modes (study, night, focus, cinema, sentry) and the owner's saved workflows, one way on
// her screen and on the wake card. Only a plain request to start one counts ("start study mode",
// "run my night routine") or the whole saved trigger ("movie mode"), never a word that merely
// appears in a sentence ("I have an exam"). Says only what really changed.
import 'package:flutter/services.dart';

import 'haley_own_settings.dart';
import 'haley_shell.dart';
import 'haley_standard_commands.dart';
import 'haley_undo.dart';
import 'haley_volume.dart';
import 'sentry_service.dart';
import 'settings_service.dart';
import 'smart_home_service.dart';
import 'system_control_service.dart';
import 'workflow_service.dart';

class HaleyCardModes {
  HaleyCardModes._();

  /// Tests replace the shell.
  static Future<String?> Function(String command)? shellForTest;

  static final _ask = RegExp(
      r'^(?:please )?(?:start|run|activate|turn on|enable|switch to|go into|go to|put (?:the )?phone (?:in|into)|begin|engage)'
      r'(?: (?:my|the|a))? (.+?) (mode|protocol|routine|workflow)(?: please)?$');

  // Dark and light mode are the theme (standard commands), never a workflow; airplane, silent and
  // the like are phone settings.
  static final _notAMode = RegExp(r'^(?:dark|light|system|night ?light|airplane|aeroplane|flight|silent|vibrate|battery saver|power saving|driving|reading|focus) mode$'
      // The morning briefing and the evening one (RoutineAutomationService).
      r'|^(?:morning|evening|night|bedtime) routine$');

  static bool wants(String said) {
    if (_trigger(said) != null) return true;
    final m = _ask.firstMatch(_clean(said));
    // "Turn on privacy mode" is a setting of her own, whatever it is called (owner's phone, Dec 12).
    return m != null && !_notAMode.hasMatch('${m[1]} ${m[2]}') && HaleyOwnSettings.parse(said) == null;
  }

  /// One of the modes by its whole name or trigger, once they are loaded and the owner's switch is on.
  static JarvisWorkflow? _trigger(String said) =>
      // "Go to sleep" is said to her, not about the phone.
      SettingsService.instance.jarvisWorkflowsEnabled && !_clean(said).endsWith('go to sleep') && HaleyOwnSettings.parse(said) == null
          ? WorkflowService.instance.findDirectMatch(said) : null;

  static String _clean(String s) => s.toLowerCase().replaceAll(RegExp(r"[?.!,]+"), '').replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Runs the mode asked for. Null when it is not one, and for sentry, which has its own way.
  static Future<String?> answer(String said) async {
    final m = _ask.firstMatch(_clean(said));
    final wf = WorkflowService.instance;
    await wf.init();
    final mode = wf.findDirectMatch(said);
    if (mode == null) return m == null || _notAMode.hasMatch('${m[1]} ${m[2]}') ? null : _none(m);
    if (mode.id == 'sentry') return null;
    if (!SettingsService.instance.jarvisWorkflowsEnabled) {
      return 'Saved workflows are off. Say "turn on saved workflows", then ask again.';
    }
    return engage(mode);
  }

  /// The brightness each starter mode gives the lights at home; 0 turns them off.
  static const _lights = {'night': 0, 'cinema': 15, 'study': 80};

  /// Puts a mode on: sound, screen and, where a home is set up, its lights. The only place that does.
  static Future<String> engage(JarvisWorkflow mode) => HaleyUndo.asOne(() async {
        final label = _label(mode);
        if (mode.id == 'sentry') {
          return await SentryService.instance.armSentry() ? mode.spokenConfirmation : 'I could not arm Sentry. It is not watching the phone.';
        }
        final set = await room(volume: mode.volume, brightness: mode.brightness);
        final changed = [for (final c in set.changed) 'the $c'], failed = [for (final r in set.refused) 'the $r'];
        final lights = _lights[mode.id], home = SmartHomeService.instance;
        // The address has a default, so it is the key that says a home is set up.
        if (lights != null && home.configured && (await SettingsService.instance.loadHomeAssistantToken()).trim().isNotEmpty) {
          final done = lights == 0 ? await home.turnOff() : await home.turnOn(brightnessPct: lights);
          done ? changed.add(lights == 0 ? 'the lights off' : 'the lights to $lights percent') : failed.add('the lights');
        }
        final open = [
          if (failed.isNotEmpty) 'I could not change ${_and(failed)}.${failed.contains('the brightness') ? ' For the brightness, allow Modify system settings in Permissions.' : ''}',
          if (set.uncertain.isNotEmpty) 'I could not see whether the ${_and(set.uncertain)} changed.',
        ].join(' ');
        if (changed.isEmpty) return open.isEmpty ? '$label mode has nothing to change.' : open;
        // The owner's own workflow is confirmed in its own words when all of it was done.
        if (open.isEmpty && !WorkflowService.starters.contains(mode.id) && mode.spokenConfirmation.trim().isNotEmpty) {
          return mode.spokenConfirmation;
        }
        return '$label mode is on. I set ${_and(changed)}.${open.isEmpty ? '' : ' $open'}';
      });

  static String _label(JarvisWorkflow w) => w.name.split(RegExp(r' [/(]| Protocol')).first.trim();

  static String _and(List<String> l) => l.length < 2 ? l.join() : '${l.sublist(0, l.length - 1).join(', ')} and ${l.last}';

  /// Volume and brightness for a routine, on either surface; report what changed
  /// and what may have changed. Fallback is only for a route that did not dispatch.
  static Future<({List<String> changed, List<String> uncertain, List<String> refused})> room({
    double? volume, double? brightness, bool Function()? stillActive,
  }) async {
    final dispatch = shellForTest ?? ((String c) => HaleyShell.run(c));
    bool active() => stillActive?.call() ?? true;
    Future<String?> shell(String command) async => active() ? await dispatch(command) : null;
    final changed = <String>[], uncertain = <String>[], refused = <String>[];
    Future<void> set(String label, double value, Future<bool> Function() first,
        Future<bool> Function() fallback) async {
      if (!active()) return;
      try {
        var done = await first();
        if (!done && active()) done = await fallback();
        if (done) {
          changed.add('$label to ${(value * 100).round()} percent');
        } else if (active()) {
          refused.add(label);
        }
      } on Object {
        // A lost dispatch reply is not a refusal. Never send another write for this setting.
        uncertain.add(label);
      }
    }
    if (volume != null) await set('media volume', volume, () => HaleyVolume.shellVolume(shell, volume),
        () => _volume(volume));
    if (brightness != null) await set('brightness', brightness, () => HaleyStandardCommands.shellBrightness(shell, brightness),
        () => SystemControlService.instance.setCheckedSystemBrightness(brightness));
    return (changed: changed, uncertain: uncertain, refused: refused);
  }

  static String _none(RegExpMatch m) {
    final names = WorkflowService.instance.workflows.map(_label).toSet().join(', ');
    return 'I have no ${m[1]} ${m[2]}. The modes I know are: $names.';
  }

  /// The media volume without the shell, through the phone's own audio service.
  static Future<bool> _volume(double v) async {
    try {
      final want = (v * 100).round();
      final now = await const MethodChannel('haley/media').invokeMethod<Object?>('volume', {'action': 'set', 'percent': want});
      return now is num && (now - want).abs() <= 8;
    } on Object {
      return false;
    }
  }
}
