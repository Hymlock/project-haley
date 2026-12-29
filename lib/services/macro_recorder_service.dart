import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_sealed_prefs.dart';

import '../models/skill.dart';
import 'haley_skill_phone.dart';
import 'haley_switch_watch.dart';
import 'haley_taught_skill.dart';
import 'skill_memory_service.dart';

/// 🪄 Autonomous "Macro Recorder" (Self-Creating Hermes Skills)
///
/// Records user interaction sequences across any application via Android
/// Accessibility events and distills them into replayable [Skill]s codified
/// in Hermes `AGENT.md`.
class MacroRecorderService extends ChangeNotifier {
  MacroRecorderService._();
  static final MacroRecorderService instance = MacroRecorderService._();

  static const _channel = MethodChannel('com.privateagent/accessibility');

  bool _isRecording = false;
  bool get isRecording => _isRecording;

  String? _activeMacroGoal;
  String? get activeMacroGoal => _activeMacroGoal;

  DateTime? _recordingStartedAt;
  SkillSnapshot? _before;
  DateTime? get recordingStartedAt => _recordingStartedAt;

  final List<Skill> _recordedMacros = [];
  List<Skill> get recordedMacros => List.unmodifiable(_recordedMacros);

  Future<void> init() async {
    await refreshMacros();
    await HaleyTaughtSkills.instance.load();
  }

  Future<void> refreshMacros() async {
    final all = await SkillMemoryService.instance.all();
    _recordedMacros.clear();
    _recordedMacros.addAll(all);
    notifyListeners();
  }

  /// The demonstration in progress, kept where both of Haley's engines read it: the one
  /// behind her screen and the one behind the wake panel. Whichever hears "save" can finish
  /// what the other started.
  static const activeKey = 'haley_macro_active';

  Future<void> _remember() async {
    final prefs = await SharedPreferences.getInstance();
    final b = _before;
    await HaleySealedPrefs.write(prefs,
        activeKey,
        jsonEncode({
          'goal': _activeMacroGoal,
          'at': _recordingStartedAt?.millisecondsSinceEpoch,
          'front': b?.front,
          'media': b?.media,
          'settings': b?.settings,
        }));
  }

  Future<void> _forget() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(activeKey);
  }

  /// True while a demonstration is being watched, whichever engine started it.
  Future<bool> recordingNow() async {
    bool native;
    try {
      native = await _channel.invokeMethod<bool>('isMacroRecording') == true;
    } on Object {
      return _isRecording;
    }
    if (!native) {
      if (_isRecording) {
        _isRecording = false;
        _activeMacroGoal = null;
        notifyListeners();
      }
      return false;
    }
    if (_isRecording) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final raw = await HaleySealedPrefs.read(prefs, activeKey);
      if (raw == null) return false;
      final j = (jsonDecode(raw) as Map).cast<String, Object?>();
      _activeMacroGoal = j['goal'] as String?;
      final at = j['at'];
      _recordingStartedAt = at is int ? DateTime.fromMillisecondsSinceEpoch(at) : DateTime.now();
      _before = SkillSnapshot(
        front: j['front'] as String?,
        media: (j['media'] as Map?)?.cast<String, Object?>(),
        settings: (j['settings'] as Map?)?.cast<String, Object?>() ?? const {},
      );
      _isRecording = true;
      notifyListeners();
      return true;
    } on Object {
      return false;
    }
  }

  /// Changes the name the demonstration will be saved under ("save it as ...").
  void nameIt(String goal) {
    if (_isRecording && goal.trim().isNotEmpty) _activeMacroGoal = goal.trim();
  }

  /// Stops watching and keeps nothing.
  Future<bool> cancelRecording() async {
    if (!_isRecording) return false;
    _isRecording = false;
    _activeMacroGoal = null;
    _recordingStartedAt = null;
    _before = null;
    notifyListeners();
    await _forget();
    try {
      await _channel.invokeListMethod<Map<dynamic, dynamic>>('stopMacroRecording');
    } on Object {
      // Nothing was being watched.
    }
    return true;
  }

  /// Begins recording user actions across apps.
  bool _startingRecording = false;

  Future<bool> startRecording(String macroGoal) async {
    final goal = macroGoal.trim();
    if (goal.isEmpty || _startingRecording || _isRecording) return false;
    _startingRecording = true;
    try {
      final started = await _channel.invokeMethod<bool>('startMacroRecording');
      if (started != true) return false;
      _before = await HaleySkillPhone.snapshot();
      await HaleySwitchWatch.instance.recording();
      _activeMacroGoal = goal;
      _recordingStartedAt = DateTime.now();
      _isRecording = true;
      try {
        await _remember();
      } on Object {
        // The note for the other engine could not be kept; this one still records.
      }
      notifyListeners();
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } finally {
      _startingRecording = false;
    }
  }
  /// Stops watching and keeps what was shown as a taught skill: what it achieved, with the
  /// taps only as the last way to do it. Null when nothing was shown.
  Future<TaughtSkill?> stopRecording({List<Map<String, dynamic>>? mockEvents}) async {
    if (!_isRecording && mockEvents == null) return null;

    final goal = _activeMacroGoal ?? 'Custom Macro';
    final before = _before ?? const SkillSnapshot();
    _isRecording = false;
    _activeMacroGoal = null;
    _recordingStartedAt = null;
    _before = null;
    notifyListeners();
    if (mockEvents == null) {
      try {
        await _forget();
      } on Object {
        // Nothing to clear.
      }
    }

    List<Map<dynamic, dynamic>> rawEvents = [];
    if (mockEvents != null) {
      rawEvents = mockEvents;
    } else {
      try {
        final list = await _channel.invokeListMethod<Map<dynamic, dynamic>>('stopMacroRecording');
        rawEvents = list ?? [];
      } catch (e) {
        debugPrint('[MacroRecorderService] Stop recording channel error: $e');
      }
    }
    if (rawEvents.isEmpty) return null;
    final skill = await HaleySkillPhone.learn(goal, rawEvents, before);
    notifyListeners();
    return skill;
  }

  /// Deletes a planner skill.
  Future<void> deleteSkill(String skillId) async {
    await SkillMemoryService.instance.delete(skillId);
    await refreshMacros();
  }
}
