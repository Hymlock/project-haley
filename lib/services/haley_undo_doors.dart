// The doors every change goes through, so that "undo" cannot be forgotten by whoever adds a feature
// (owner, Dec 12: "We have to have the system that actually is robust enough to not fail in the first
// place"). Nothing has to be called: both doors sit underneath the app.
//  * [HaleyPrefsDoor] is the store behind every SharedPreferences write. A write made while a request
//    of the owner runs (HaleyUndo.asOne) is filed with the value from before.
//  * [HaleyDoorMessenger] carries every call into Android. What a method does is listed once in
//    [HaleyCalls]; a change nobody filed a way back for is filed as "cannot", so undo tells the truth.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_android/shared_preferences_android.dart';
import 'package:shared_preferences_platform_interface/method_channel_shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import '../theme/haley_look.dart';
import 'calendar_reminder_service.dart';
import 'haley_approvals.dart';
import 'haley_nearby.dart';
import 'haley_owner_check.dart';
import 'haley_personality_growth.dart';
import 'haley_phrasing.dart';
import 'haley_pipeline_store.dart';
import 'haley_taught_skill.dart';
import 'haley_undo.dart';
import 'hermes_evolution_service.dart';
import 'notes_knowledge_service.dart';
import 'personality_service.dart';
import 'settings_service.dart';
import 'todo_service.dart';
import 'workflow_service.dart';

/// What a stored value is to the owner.
sealed class Kept {
  const Kept();
}

/// Haley's own bookkeeping: not something she did for the owner.
final class Quiet extends Kept {
  const Quiet();
}

/// A setting. [take] makes whoever holds it in memory read it again.
final class Setting extends Kept {
  const Setting([this.take]);
  final Future<void> Function()? take;
}

/// A list of the owner's things (notes, skills). A feature that files its own, better way back for
/// one of them comes first; without one the whole list goes back to how it was.
final class Things extends Kept {
  const Things(this.take);
  final Future<void> Function() take;
}

/// Not put back by undo, with the reason.
final class Fixed extends Kept {
  const Fixed(this.say);
  final String say;
}

class HaleyPrefsDoor extends SharedPreferencesStorePlatform {
  HaleyPrefsDoor(this._inner);

  final SharedPreferencesStorePlatform _inner;

  /// The writes waiting their turn: one that first reads the value from before must not land after
  /// a later one.
  Future<void>? _line;

  /// Under every read and write of this engine from here on. Called first thing at the start.
  static void install() {
    if (SharedPreferencesStorePlatform.instance is! HaleyPrefsDoor) {
      SharedPreferencesStorePlatform.instance = HaleyPrefsDoor(SharedPreferencesStorePlatform.instance);
    }
  }

  static const _quiet = Quiet(), _setting = Setting();
  static final Map<String, Kept> kinds = {
    for (final k in const [
      'ai_api_key', 'telegram_token', 'telegram_offset', 'haley_online_ready', 'haley_online_hearing', 'haley_online_pictures', 'haley_online_sounds', 'haley_online_songs', 'haley_model_links', 'haley_online_label', 'haley_google_online_consent',
      'haley_conversation_log_v1', 'jarvis_memory_history_v1', 'haley_open_turn_v1', 'haley_open_turn_v2', 'haley_memory_last_tidy_v1',
      'growth_tally_v1', 'haley_phrasing_cache_v1', 'haley_runs_v1', 'haley_step_seconds_v1', 'haley_parked_v1', 'haley_install_picked', 'haley.shortcut_labels',
      'haley_accounts_health', 'haley_accounts_erase', 'haley_account_context_generation', 'haley_digest_read_at', 'haley_digest_epoch', 'haley_digest_cursor', 'haley_digest_sequence',
      'haley_photo_search_done', 'haley_chat_tried', 'haley_chat_astray', 'haley_setting_routes_proven_v1', 'haley_learned_settings_v1',
      'task_history_v1', 'files.lastTrash', 'files.trashed', 'haley.studio.history.v1', 'haley.studio.legacyImported',
      'haley_model_vault_offered', 'haley_starter_files_intro_v1', 'hermes_last_evolved_v2', 'hermes_evolution_log_v2',
      'onboarding_complete', 'haley_look_learned_v1', 'haley_look_accent_v1', 'haley_experience', 'haley_macro_active', 'skill_memory_v1',
      'haley_workflow_planning_draft_v1', 'haley.studio.settings.v1',
      'haley_auto_greeting_local_day', 'files.view.v1', 'haley_connectors_sign_in', 'haley_move_seen_v1', 'haley_forgotten_v1',
      'haley_home_token_bound_v1', 'haley_clock_timers_v1', 'haley_dated_alarm_told_v1', 'haley_nearby_seen_v1', 'haley_proactive_said',
      // Recall undo restores the Boolean through HaleyMemory, never an old consent generation.
      'haley_library_folders_v1', 'haley_memory_recall_policy_v1',
    ])
      k: _quiet,
    // What is read from the store each time it is used: putting the value back is enough.
    for (final k in const [
      'ai_provider', 'ai_base_url', 'ai_model', 'ai_max_tokens', 'ai_temperature', 'ai_use_system_prompt', 'agent_max_steps',
      'agent_step_delay_ms', 'agent_skills_enabled', 'telegram_enabled', 'telegram_allowed_chats', 'telegram_owner_chat', 'telegram_owner_checked', 'telegram_screen_after',
      'confirm_risky_actions', 'haley_online_allowed', 'haley_online_voice_selected', 'haley_online_sees_turns', 'haley_phone_sounds_allowed', 'jarvis_always_on',
      'jarvis_auto_speak_enabled', 'jarvis_use_neural_voice', 'jarvis_neural_voice', 'jarvis_workflows_enabled',
      'jarvis_screen_style', 'jarvis_voice', 'local_first_privacy_mode', 'proactive_battery_alert', 'proactive_charging', 'proactive_greeting',
      'proactive_commute_enabled', 'proactive_meeting_reminders', 'proactive_morning_briefing_prompt', 'proactive_night_mode_prompt',
      'proactive_study_prompt', 'proactive_task_reminder_prompt', 'proactive_voice_confirmation_enabled', 'smart_home_enabled',
      'smart_home_live', 'smart_home_default_entity', 'smart_home_ha_url', 'commute_home_address', 'commute_work_address',
      'ui_app_mode', 'ui_theme_mode', 'voice_feedback', 'haley_accounts', 'haley_google_online', 'haley_chat_reply', 'haley_chat_read',
      'haley_chat_answer', 'haley_otp_type', 'haley_otp_auto', 'haley_output_hidden_v1', 'haley_output_cleared_before_v1',
      'haley_output_retention_days_v1', 'haley_photo_search', 'haley_interpreter_languages', 'haley_recording_notes_on', 'haley_direct_setting_routes',
      'haley_learn_settings', 'haley_skill_shell', 'haley_install_apps', 'haley_file_drop', 'haley_file_drop_history', 'haley_timer_gestures', 'haley_call_direct', 'files.bookmarks', 'haley_card_auto_dock', 'haley_services_off', 'haley_nearby_network',
    ])
      k: _setting,
    'smart_home_ha_token': const Fixed('That was a key, and I do not keep old keys. Enter it again in Settings.'),
    // Revisiting this setting generates a fresh selection identity. Restoring
    // the old identity could make a pending photo review look current again.
    'haley_vision_provider_choice_v1': const Fixed('Choose the online picture reader again in Model selection. No photo approval is saved.'),
    'haley_owner_check': const Fixed('That one is changed only in Permissions, with your own check.'),
    'haley_voice_id': const Fixed('That one is changed only in Permissions, with your own check.'),
    'haley_digest_on': const Fixed('Use Notification digest in Permissions. Cleared previews do not come back.'),
    HaleyOwnerCheck.twiceKey: const Fixed('That one is changed only in Permissions, with your own check.'),
    HaleyOwnerCheck.allowKey: const Fixed('That one is changed only in Permissions, with your own check.'),
    'haley_accounts_list': const Fixed('Connecting and disconnecting accounts is done in Permissions, under Connected accounts.'),
    'haley_connectors': const Fixed('Connecting and disconnecting services is done in Permissions, under Connected accounts.'),
    'haley_timers_v1': const Fixed('I cannot put that timer back by myself. Ask me to set it again.'),
    'haley_sensor_places_v1': const Fixed('I cannot take that saved place back by myself. Tell me to forget it instead.'),
    'haley.studio.graphs.v1': const Fixed('A Studio project has its own undo, inside the Studio.'),
    'personality_archetype': const Setting(_personality),
    'personality_humor': const Setting(_personality),
    'personality_formality': const Setting(_personality),
    'personality_emotional_awareness': const Setting(_personality),
    'hermes_soul_md_v2': const Setting(_soul),
    'hermes_user_md_v2': const Setting(_soul),
    'hermes_agent_md_v2': const Setting(_soul),
    'growth_learn_told_v1': Setting(HaleyPersonalityGrowth.instance.refresh),
    'growth_learn_patterns_v1': Setting(HaleyPersonalityGrowth.instance.refresh),
    'haley_short_answers': Setting(HaleyPhrasing.instance.refresh),
    'haley_speech_variety_v1': Setting(HaleyPhrasing.instance.refresh),
    'haley_always_allow_v2': Setting(HaleyApprovals.instance.refresh),
    'haley_look_mode_v1': Setting(HaleyLook.instance.init),
    'jarvis_todos_v1': Things(TodoService.instance.refresh),
    'jarvis_notes_knowledge_v1': Things(NotesKnowledgeService.instance.refresh),
    'jarvis_workflows_v1': Things(WorkflowService.instance.refresh),
    'jarvis_calendar_items_v1': Things(CalendarReminderService.instance.load),
    'haley_taught_skills_v1': const Things(_skills),
    'haley_nearby_book_v1': Things(() => HaleyNearby.instance.load(again: true)),
    // Facts she picked up by herself, and only a forget takes them away.
    'jarvis_memory_facts_v1': _quiet,
    'haley.pipelines.v2': Things(HaleyPipelineStore.instance.load),
  };

  /// Names made while running: one for each provider, trigger, memory area and so on.
  static final List<(RegExp, Kept)> families = [
    (RegExp(r'^ai_choice_'), _setting),
    (RegExp(r'^ai_key_turn_|^haley_online_turn$'), _quiet),
    (RegExp(r'^studio_trigger_'), _setting),
    (RegExp(r'^haley_default_'), _setting),
    (RegExp(r'^haley_memory_switch_'), _setting),
    (RegExp(r'^haley_name_alias_'), _quiet),
    (RegExp(r'^haley_service_health_'), _quiet),
    (RegExp(r'^haley_sensor_'), _setting),
  ];

  static Future<void> _personality() => PersonalityService.instance.reload();
  static Future<void> _soul() => HermesEvolutionService.instance.reload();
  static Future<void> _skills() => HaleyTaughtSkills.instance.load(again: true);

  /// A name nobody has listed counts as a setting: it goes back, and the suite asks for it to be
  /// listed.
  static Kept kind(String key) => kinds[key] ?? families.where((f) => f.$1.hasMatch(key)).firstOrNull?.$2 ?? _setting;

  static bool listed(String key) => kinds.containsKey(key) || families.any((f) => f.$1.hasMatch(key));

  static const _prefix = 'flutter.';

  Future<bool> _write(String full, Object? now, Future<bool> Function() go) {
    final scope = UndoScope.current, before = _line;
    if (scope == null || !scope.live || !full.startsWith(_prefix) || kind(full.substring(_prefix.length)) is Quiet) {
      return before == null ? go() : before.then((_) => go());
    }
    final done = _kept(scope, full, now, go, before);
    final line = done.then<void>((_) {}, onError: (Object _) {});
    _line = line;
    unawaited(line.whenComplete(() {
      if (identical(_line, line)) _line = null;
    }));
    return done;
  }

  Future<bool> _kept(UndoScope scope, String full, Object? now, Future<bool> Function() go, Future<void>? before) async {
    if (before != null) await before;
    // Read from the store itself: the other engine may have written it since this one last looked.
    var known = true;
    Object? was;
    try {
      was = (await _inner.getAllWithParameters(GetAllParameters(filter: PreferencesFilter(prefix: _prefix, allowList: {full}))))[full];
    } on Object {
      known = false;
    }
    final ok = await go();
    if (!ok || known && _same(was, now)) return ok;
    final key = full.substring(_prefix.length), k = kind(key);
    if (k is Fixed) {
      scope.changed(k.say);
    } else if (known) {
      _filed(scope).add(key, was, now);
    } else {
      scope.changed(HaleyCalls._default);
    }
    return ok;
  }

  static final _open = Expando<_PrefWay>();
  static _PrefWay _filed(UndoScope s) {
    final w = _open[s];
    return w != null && !w.taken ? w : _open[s] = _PrefWay(s);
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) => _write(key, value, () => _inner.setValue(valueType, key, value));
  @override
  Future<bool> remove(String key) => _write(key, null, () => _inner.remove(key));

  @override
  Future<Map<String, Object>> getAll() => _inner.getAll();
  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) => _inner.getAllWithParameters(parameters);
  @override
  Future<bool> clear() => _inner.clear();

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) => _inner.clearWithParameters(parameters);
}

bool _same(Object? a, Object? b) => a is List && b is List ? listEquals(a, b) : a == b;

/// Everything one request wrote into the store, as one way back.
class _PrefWay {
  _PrefWay(this.scope);
  final UndoScope scope;
  final _changes = <String, (Object? was, Object? now)>{};
  bool taken = false, _told = false;

  void add(String key, Object? was, Object? now) {
    final first = _changes[key];
    _changes[key] = (first == null ? was : first.$1, now);
    if (_told) return;
    _told = true;
    HaleyUndo.instance.file(scope, () {
      taken = true;
      final hand = scope.byHand > 0;
      return _back(Map.of(_changes), (key) => hand && HaleyPrefsDoor.kind(key) is Things, silent: hand);
    });
  }

  static Future<Undone> _back(Map<String, (Object?, Object?)> changes, bool Function(String key) skip, {bool silent = false}) async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final back = <String, (Object?, Object?)>{};
    var since = false;
    for (final MapEntry(:key, value: (was, now)) in changes.entries) {
      if (skip(key)) continue;
      final held = p.get(key) is List ? p.getStringList(key) : p.get(key);
      if (_same(held, was)) continue;
      if (!_same(held, now)) {
        since = true;
        continue;
      }
      final ok = switch (was) {
        null => await p.remove(key),
        final bool v => await p.setBool(key, v),
        final int v => await p.setInt(key, v),
        final double v => await p.setDouble(key, v),
        final String v => await p.setString(key, v),
        final List v => await p.setStringList(key, [for (final s in v) '$s']),
        _ => false,
      };
      if (!ok) return const Undone.failed('Your phone would not save that, so I could not put it back.');
      back[key] = (now, was);
    }
    final takes = {
      for (final k in back.keys)
        switch (HaleyPrefsDoor.kind(k)) { Setting(:final take) => take, Things(:final take) => take, _ => null },
    };
    for (final take in takes.nonNulls) {
      try {
        await take();
      } on Object {
        // The store is right; that part reads it at its next start.
      }
    }
    if (back.isNotEmpty) {
      await SettingsService.instance.putBack();
      return Undone.done(silent ? '' : since ? 'That is back how it was, except what has been changed since.' : 'That is back how it was.',
          redo: () => _back(back, (_) => false, silent: silent));
    }
    // Nothing left to do here: whoever filed the rest of this request says how it went.
    if (silent) return const Undone.nothing();
    return since ? const Undone.gone('That has been changed since, so I left it.') : const Undone.gone();
  }
}

/// What each method of Android's side does. A method not listed here fails a test; on the phone it
/// runs, and undo says it cannot take it back.
enum CallKind { reads, changes, leaves, view }

abstract final class HaleyCalls {
  static const _r = CallKind.reads, _c = CallKind.changes, _l = CallKind.leaves, _v = CallKind.view;

  /// channel: {kind: names}. "Reads" also means what only makes Haley speak, listen, draw or work
  /// inside her own cards and caches, and Android's own questions to the owner.
  static const table = <String, Map<CallKind, String>>{
    'com.local.haley/embedded_chat': {_r: 'warmed beginPlanner endPlanner cancel lastTiming cutOff resident warming busy cancelRephrase rephrase plan chat chatFull'},
    'haley/place_reminders': {_r: 'list', _c: 'arm cancel'},
    'haley/diagnostics': {_c: 'save'},
    'haley/arrival': {_r: 'mark came callStarted known', _v: 'again'},
    'haley/move': {_r: 'about pick pack unpack progress installed', _c: 'restart discard', _v: 'appPage'},
    'haley/return': {_r: 'site'},
    'haley/office': {_r: 'available open close find freeName selectedText session pauseAssistant resumeAssistant setSurfaceDialogBlocked setSurfaceEngaged', _c: 'uno saveCopy'},
    'haley/adb': {_r: 'status tellOff pairStart pairStop pair connect restart startShizuku offlinePortOn', _c: 'run offlinePort', _v: 'openDeveloperOptions'},
    'haley/app_control': {_r: 'models mic wakeListening', _c: 'setModel setVoicePace'},
    'haley/card_focus': {_r: 'order'},
    'haley/card_host': {_r: 'allCards areas tick', _v: 'photoReview'},
    'com.local.haley/headless_turn': {_r: 'announce queuePending ready'},
    'com.local.haley/device_facts': {_r: 'read answer setting'},
    'com.local.haley/generated_audio': {
      _r: 'available generate songAvailable song list preview play previewStatus stopPlayback prepareExport prepareSound cancelSound cancelExport cancel rename',
      _c: 'confirmExport confirmSound forget',
    },
    'com.local.haley/generated_images': {
      _r: 'available generate change registerEdit list preview prepareExport cancelExport cancel rename',
      _c: 'saveToPictures confirmExport forget',
    },
    'com.local.haley/location': {_r: 'fix speed'},
    'com.local.haley/model_vault': {_r: 'status scan cancel importFile importUri takeIn pick inventory peek judge setAddress dropOwn', _c: 'download addOwn', _v: 'openAccess'},
    'haley/nearby': {_r: 'services attached near', _v: 'open print'},
    'haley/owner_check': {_r: 'available ask ownCopy'},
    'com.local.haley/permission_setup': {
      _r: 'state',
      _v: 'open package accessibility notificationAccess systemSettings usageAccess allFiles battery overlay assistant doNotDisturb developer secureSettings',
    },
    'haley/phone_theme': {_r: 'read analyse'},
    'haley/queue_locks': {_r: 'directory incarnation acquire release'},
    // Her own bookkeeping, what both engines keep together (haley_record.dart): no entry of its own.
    'haley/record': {_r: 'swap'},
    'haley/sensor_record': {_r: 'arm status capabilities sensors alerts mayAlert query buckets sampleNow blob fallStatus canTagSounds pairedHashes pairedSensors selectedSensor needsSensorConnect claimBlob', _c: 'forget delete undo acceptOlder setBlob setAlerts chooseSensor keepPulse importSteps resetStepCounter restartSensorReading allowUwb fallConfigure fallOk fallHelp'},
    'haley/timer_gestures': {_r: 'schedule cancel'},
    'haley/bubble': {_r: 'isOn allowed cardUp working', _c: 'show hide'},
    'haley/air_gestures': {_r: 'isOn', _c: 'start stop try'},
    'haley/undo': {_r: 'did cannot moved undo'},
    'com.local.haley/jarvis_wake': {_r: 'start startManual stop ready'},
    // Android tells Haley a tapped result arrived while she was already in front: she shows it.
    'com.local.haley/tapped': {_v: 'arrived'},
    'com.local.haley/local_voice': {
      _r: 'ready start startManual startDictation backgroundWakeStatus resumeBackgroundWake wakeStatus tryWakePhrase cancelWakePhrase wakeLearning wakeLearningAction wakeClips wakeClip '
          'wakeTakes wakeTakeRecord wakeTakesSave lockedWake edgeGlow bargeIn followUp softwareEcho playbackSound backgroundTools closeApps processorOnly engine engineCores engineContext engineTemperature setPersona '
          'voices onlineAllowed available stop takeTapped diag keepAlive speakOutputOnly cancelOutputOnly cancelSpeech speak speakTracked speakMore setVoice',
      _c: 'startBackgroundWake stopBackgroundWake wakeTakesClear setEdgeGlow setBargeIn setFollowUp setSoftwareEcho setPlaybackSound setBackgroundTools '
          'setCloseApps setLockedWake setProcessorOnly setEngineCores setEngineContext setEngineTemperature',
    },
    'com.local.haley/voice_readiness': {_r: 'status', _v: 'openSettings assistant appDetails'},
    'com.local.haley/vision': {_r: 'available cancel describe'},
    'haley/owner_memory': {_r: 'load loadChecked commit commitChecked', _c: 'reset'},
    'haley/reader': {_r: 'handle beginTextRead cancelTextRead releaseTextRead readText readFile hold status books forget',
      _v: 'readScreenPage'},
    'com.local.haley/assistant_role': {_r: 'status', _v: 'openSettings'},
    'haley/away': {_r: 'mayPoll unlocked', _v: 'receiving stopReceiving claimReminder finishReminder'},
    'haley/backup': {_r: 'list open', _c: 'export delete'},
    'haley/calendar': {_r: 'granted events mayWrite calendars nextBegin', _c: 'add move remove putBack'},
    'haley/chat': {_r: 'status apps recent prepare cancel stage unstage handed choose refresh repair typeStop typeTakeBack', _l: 'commit typeSend', _v: 'open compose type'},
    'haley/clock_commands': {_r: 'clockPackage nextAlarm clockChoice', _c: 'setAlarm timerNote alarmSwitch clockUse'},
    'haley/code_git': {_r: 'log commit'},
    'haley/code_scratchpad': {_r: 'available', _v: 'open'},
    'haley/companion': {_r: 'clipboard whoIsCalling prepareNotificationClear', _c: 'copy copySelected clearNotifications paste typeFocused'},
    'haley/digest': {_r: 'state list validate consume', _c: 'setEnabled'},
    'haley/document': {_r: 'available reset camera pick openFromFolder openShared page read current originalPdfSize reviewOriginal reviewChart findText readForNarration readPictureText', _c: 'exportFile', _v: 'printOriginal'},
    'haley/erase': {_c: 'eraseEverything'},
    'haley/files': {
      // copyIn files a copy of what she just made: undoing the making is the maker's.
      _r: 'progress cancel access openShizuku list stat readPresentation readReport search storage stage chosenFolder copyIn apkInfo canInstall free selectedPreview selectedPreviewValid selectedPreviewCancel',
      _c: 'writeNew mkdir rename move copy zip archive unzip trash restore deleteForever',
      _v: 'open share settings install installSettings',
    },
    'com.local.haley/folder_access': {
      _r: 'currentTree hasReadAccess chooseFolder hasImageExportFolder listSelectedFolder listTree',
      _c: 'revokeSelectedFolder applyBatchStep renamePath copyPath movePath deletePath createFolder createFile',
    },
    'haley/headless_inbox': {_r: 'recentMessages recent unlocked'},
    'haley/voice_apps': {_r: 'apps maker phoneDefault', _v: 'open gamePanel'},
    'haley/hearing': {_r: 'look note'},
    // Conversation retirement only deletes an obsolete derived cache. Undo
    // must not recreate copies that bypass the sealed memory store.
    'haley/knowledge': {_r: 'put prune indexFolder search status clear photoIndexState photoCandidates retireConversationCopies', _c: 'setPhotoIndex forgetPhotoIndex'},
    'haley/live_camera': {
      _r: 'frame status held light zoom turn readText caption say',
      _v: 'open close',
      _c: 'photo startVideo stopVideo',
    },
    'haley/circle': {_r: 'frame readText caption status held say', _v: 'open close', _c: 'copy'},
    'haley/local_network': {_r: 'granted request'},
    'com.privateagent/accessibility': {
      _r: 'startMacroRecording stopMacroRecording isMacroRecording frontPackage appInFront homePackages isServiceEnabled screenHelp dumpScreen screenMark ownerOnly isAccessibilityPackaged '
          'isNotificationListenerEnabled getScreenSize takeScreenshot getBatteryStatus playAudioFile stopAudio captureCameraPhoto '
          'getSystemDiagnostics getInstalledApps getAppUsageStats hasUsageStatsPermission isSentryArmed getChargingTelemetry getNetworkArpTable',
      _c: 'clickAt press swipe scroll move typeText pressKey setTorch startSentryMode stopSentryMode',
      _l: 'sendSms',
      _v: 'closeRecent openAccessibilitySettings openAppInfoSettings openNotificationListenerSettings openOverlaySettings openBatteryOptimizationSettings openUsageStatsSettings',
    },
    'com.privateagent/speech': {_r: 'startListening stopListening notifyMediaStarted isAvailable'},
    'haley/media': {_r: 'state buttonState queue appsNamed volumeTarget', _c: 'mediaKey control button playQueueItem playFromSearch volume setSleepTimer cancelSleepTimer', _v: 'launch'},
    'haley/media_library': {_r: 'search photos photo reviewPhotos untrash import', _c: 'trash'},
    'haley/studio_bridge': {_c: 'ask sounds'},
    'haley/voice_id': {_r: 'who status confirm', _c: 'forget'},
    'haley/interpreter': {_r: 'model state listen stop close awake say sayDeviceOffline voiceReady voices', _v: 'installVoices'},
    'haley/memory': {_r: 'info'},
    'haley/models': {_r: 'list first line progress jobProgress progressStart progressSet progressClose others compare picks rerunPlan offer', _c: 'stopOther pick delete rerunPicker putBack putBackCleared'},
    'haley/otp': {_r: 'status type forget'},
    'haley/phone_commands': {_c: 'ringer call'},
    'com.local.haley/photo_picker': {_r: 'pick'},
    'haley/picture': {_r: 'crop rotate qrScan qrMake'},
    'haley/picture_edit': {_r: 'apply rotate flip crop resize brightness contrast saturation grayscale'},
    'haley/recording_notes': {_r: 'available progress cancel transcribe'},
    'haley/link': {_r: 'network deviceKey', _c: 'exchange schedule'},
    'haley/secrets': {_r: 'put get remove seal open writeHomeAccess'},
    'haley/semantic': {_r: 'score clear'},
    'haley/share_files': {_r: 'list sizeOf mediaPath readAloud bytes', _c: 'remove clear'},
    'haley/share': {_r: 'take'},
    'com.local.haley/studio_script': {_r: 'available run runCode stopCode'},
    'com.local.haley/studio_triggers': {_r: 'unlocked setPlaces setSensors setEnabled'},
    'haley/translate': {_r: 'status cancel translate packs'},
    'haley/sound_removal': {_r: 'get due declined', _c: 'set'},
    'haley/writing_tools': {_r: 'get', _c: 'set'},
    // Plugins.
    'dev.fluttercommunity.plus/android_intent': {
      _r: 'canResolveActivity getResolvedActivity',
      _v: 'launch launchChooser sendBroadcast sendService parseAndLaunch launchService',
    },
    'dev.fluttercommunity.plus/share': {_v: '*'},
    'dexterous.com/flutter/local_notifications': {_r: '*'},
    'flutter.baseflow.com/permissions/methods': {_r: '*'},
    'flutter_tts': {_r: '*'},
    'flutter_contacts': {_r: '*', _c: 'create update delete insert insertContact updateContact deleteContact'},
    'installed_apps': {_r: '*', _v: 'startApp openSettings', _c: 'uninstallApp'},
    'shizuku_api': {_r: '*', _c: 'runCommand'},
    'plugin.csdcorp.com/speech_to_text': {_r: '*'},
    'github.com/aaassseee/screen_brightness': {_r: '*', _c: 'setSystemScreenBrightness setApplicationScreenBrightness'},
    'com.kurenai7968.volume_controller.method': {_r: '*', _c: 'setVolume setMute'},
    'com.llfbandit.record/messages': {_r: '*'},
    'crossingthestreams.io/flutter_appauth': {_r: '*'},
  };

  /// Whole families of plugin channels that change nothing of the owner's.
  static const quiet = [
    'flutter/', 'plugins.flutter.io/', 'dev.flutter.pigeon.', 'com.alexmercerind/', 'flutter.arthenica.com/', 'simform_audio_waveforms',
    'dev.fluttercommunity.plus/package_info',
  ];

  static final Map<String, CallKind> _kinds = {
    for (final MapEntry(key: channel, value: kinds) in table.entries)
      for (final MapEntry(key: kind, value: names) in kinds.entries)
        for (final name in names.split(' ')) '$channel $name': kind,
  };

  static CallKind? kind(String channel, String method) =>
      _kinds['$channel $method'] ?? _kinds['$channel *'] ?? (quiet.any(channel.startsWith) ? _r : null);

  /// What undo says when no better way was filed. '' is a step too small to speak of; the default
  /// fits the rest.
  static const said = <String, String>{
    'com.privateagent/accessibility clickAt': _tapped,
    'com.privateagent/accessibility press': _tapped,
    'com.privateagent/accessibility typeText': _tapped,
    'com.privateagent/accessibility swipe': '',
    'com.privateagent/accessibility scroll': '',
    'com.privateagent/accessibility move': '',
    'com.privateagent/accessibility pressKey': '',
    'com.privateagent/accessibility sendSms': _gone,
    'haley/chat commit': _gone,
    'haley/chat typeSend': _gone,
    'haley/clock_commands setAlarm': 'That is in your Clock app now. Change it or delete it there.',
    'haley/clock_commands timerNote': 'That was the timer in your Clock app. Ask me to set it again.',
    'haley/clock_commands alarmSwitch': 'That alarm is in your Clock app. Switch it there.',
    'haley/clock_commands clockUse': 'Say use my other clock to change it.',
    'haley/office saveCopy': 'That copy is saved in your folder. Ask me to delete it if you do not want it.',
    'haley/companion copy': 'I put that on your clipboard, and I do not keep what was there before.',
    'haley/companion typeFocused': 'Use the editor’s Undo to undo typing in another app.',
    'haley/companion clearNotifications': 'Cleared notifications cannot be brought back.',
    'haley/knowledge forgetPhotoIndex': 'Forgotten photo descriptions cannot be brought back. The photos are unchanged.',
    'haley/media control': _playing,
    'haley/media mediaKey': _playing,
    'haley/media playQueueItem': _playing,
    'haley/media playFromSearch': _playing,
    'haley/phone_commands call': 'A call cannot be taken back.',
    'haley/erase eraseEverything': _erased,
    'haley/sensor_record fallConfigure': 'Change the fall check in Sensors.',
    'haley/sensor_record fallOk': 'A cancelled fall check cannot be restarted.',
    'haley/sensor_record fallHelp': 'A text already handed to the phone cannot be recalled.',
    'haley/sensor_record importSteps': 'You can delete imported readings in Sensors.',
    'haley/sensor_record allowUwb': 'Change Nearby devices access in Android settings.',
    'haley/sensor_record chooseSensor': 'Use Undo on the sensor page or choose the previous sensor again.',
    'haley/sensor_record keepPulse': 'You can remove saved readings in Sensor history.',
    'haley/sensor_record forget': _erased,
    'haley/sensor_record setBlob': 'I cannot take that saved place back by myself. Tell me to forget it instead.',
    'haley/sensor_record setAlerts': 'I cannot take that sensor alert back by myself. Tell me to stop it instead.',
    'haley/sensor_record acceptOlder': 'The older sensor record is in use now. Tell me to delete it if you do not want it.',
    'haley/owner_memory reset': _erased,
  };
  static const _tapped = 'What I tapped in another app stays as it is. I cannot undo that from here.';
  static const _gone = 'That has gone out, so I cannot take it back.';
  static const _erased = 'That was erased for good, so I cannot bring it back.';
  static const _playing = 'I cannot turn playback back to where it was. Tell me what to play.';
  static const _default = 'I changed something on your phone that I cannot put back by myself. Tell me how you want it and I will set it.';

  static String sentence(String channel, String method) => said['$channel $method'] ?? _default;

  /// A command that only looks, or opens something. Anything else counts as a change.
  static final _looks = RegExp(r'^\s*(?:settings (?:get|list) |getprop\b|dumpsys\b|echo\b|id\b|pm list |pm path |cmd uimode night\s*$|cmd notification get_dnd|'
      r'cmd \S+ (?:get|is|list|query|status)\S*|cmd media_session volume .*--get|media volume .*--get|ls\b|cat /proc|wm size\s*$|wm density\s*$|'
      r'am start |cmd activity start)');
  static bool looks(String command) => _looks.hasMatch(command);

  /// What can be read before it is changed: the call that reads it, and the call arguments that put
  /// a reading back. Null arguments: that reading cannot be set.
  static final paired = <String, PhoneState>{
    for (final MapEntry(key: set, value: read) in const {
      'setEdgeGlow': 'edgeGlow', 'setBargeIn': 'bargeIn', 'setSoftwareEcho': 'softwareEcho', 'setPlaybackSound': 'playbackSound',
      'setBackgroundTools': 'backgroundTools', 'setCloseApps': 'closeApps', 'setProcessorOnly': 'processorOnly', 'setLockedWake': 'lockedWake', 'setFollowUp': 'followUp',
    }.entries)
      'com.local.haley/local_voice $set': PhoneState(read, _switch, 'That switch'),
    'com.local.haley/local_voice setEngineContext': PhoneState('engineContext', (was) => was, 'The offline context length'),
    'com.local.haley/local_voice setEngineTemperature': PhoneState('engineTemperature', (was) => was, 'The offline temperature'),
    'com.local.haley/local_voice setEngineCores': PhoneState('engineCores', (was) => was, 'The processor cores'),
    'haley/adb offlinePort': PhoneState('offlinePortOn', (was) => was, 'That switch'),
    'haley/sound_removal set': PhoneState('get', (was) => was, 'That switch'),
    'haley/writing_tools set': PhoneState('get', (was) => {'on': was}, 'That switch'),
    'haley/media volume': PhoneState('volume', (was) => {'action': 'set', 'percent': was}, 'The volume', ask: const {'action': 'read'}, near: 4),
    'com.kurenai7968.volume_controller.method setVolume':
        PhoneState('getVolume', (was) => {'volume': was, 'showSystemUI': false}, 'The volume', near: 0.04),
    'com.kurenai7968.volume_controller.method setMute': PhoneState('isMuted', (was) => {'isMute': was, 'showSystemUI': false}, 'The sound'),
    'github.com/aaassseee/screen_brightness setSystemScreenBrightness':
        PhoneState('getSystemScreenBrightness', (was) => {'brightness': was}, 'The brightness', near: 0.02),
    'haley/phone_commands ringer':
        PhoneState('ringer', (was) => {'mode': '$was'.startsWith('is_') ? '$was'.substring(3) : 'BAD'}, 'The sound mode', ask: const {'mode': 'read'}),
  };

  /// A switch is set with what its reading says: plainly on or off, or the whole reading.
  static Object? _switch(Object was) => was is Map && was['mode'] is! String ? was['on'] : was;
}

/// One thing on the phone that can be read, and set to a reading again.
final class PhoneState {
  const PhoneState(this.read, this.args, this.name, {this.ask, this.near = 0});
  final String read, name;
  final Object? Function(Object was) args;
  final Object? ask;
  final num near;

  /// The same for the one volume [call] is about: each has its own level.
  PhoneState of(Object? call) {
    final on = call is Map ? call['stream'] : null, asks = ask;
    if (on == null || asks is! Map) return this;
    return PhoneState(read, (was) => {...args(was)! as Map, 'stream': on}, 'That volume', ask: {...asks, 'stream': on}, near: near);
  }

  /// Numbers come back from the phone rounded to its own steps.
  bool same(Object? a, Object? b) => a is num && b is num ? (a - b).abs() <= near : '$a' == '$b';
}

/// The binding of both of Haley's engines: every message to Android passes [HaleyDoorMessenger].
class HaleyBinding extends WidgetsFlutterBinding {
  static bool _made = false;

  /// Call before anything else, in place of WidgetsFlutterBinding.ensureInitialized().
  static void ensure() {
    if (!_made) {
      _made = true;
      // Every plugin's Android side in Dart (paths, preferences and the rest), for both engines,
      // once per engine and before anything wraps or replaces one (the prefs door below): the
      // windowless engine starts at headlessMain, where each one could be the platform-interface
      // default with no Android side (the panel's file jobs: "The shared job queue is
      // unavailable"). dart:ui runs it at most once per isolate.
      if (Platform.isAndroid) DartPluginRegistrant.ensureInitialized();
      HaleyBinding();
    }
    // A signed release start reached this with the store still the platform-interface default (its
    // MethodChannel has no Android side), so the door wrapped a store that cannot answer. Put the
    // Android store in place first; a custom, mock or already wrapped store is left alone.
    if (defaultTargetPlatform == TargetPlatform.android &&
        SharedPreferencesStorePlatform.instance is MethodChannelSharedPreferencesStore) {
      SharedPreferencesAndroid.registerWith();
    }
    HaleyPrefsDoor.install();
  }

  @override
  BinaryMessenger createBinaryMessenger() => HaleyDoorMessenger(super.createBinaryMessenger());
}

class HaleyDoorMessenger implements BinaryMessenger {
  HaleyDoorMessenger(this._inner);
  final BinaryMessenger _inner;
  static const _codec = StandardMethodCodec();

  @override
  Future<void> handlePlatformMessage(String channel, ByteData? data, PlatformMessageResponseCallback? callback) =>
      // ignore: deprecated_member_use
      _inner.handlePlatformMessage(channel, data, callback);
  @override
  void setMessageHandler(String channel, MessageHandler? handler) => _inner.setMessageHandler(channel, handler);

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    final scope = UndoScope.current;
    if (message == null || scope == null || !scope.live) return _inner.send(channel, message);
    if (channel == 'flutter/platform') {
      if (message.lengthInBytes < 200000 && _text(message).contains('Clipboard.setData')) {
        scope.changed(HaleyCalls.sentence('haley/companion', 'copy'));
      }
      return _inner.send(channel, message);
    }
    if (channel.startsWith('dev.flutter.pigeon.url_launcher') && channel.endsWith('.launchUrl')) {
      HaleyUndo.instance.moved();
      return _inner.send(channel, message);
    }
    final method = _name(message);
    final kind = method == null ? CallKind.reads : HaleyCalls.kind(channel, method);
    if (kind == CallKind.reads) return _inner.send(channel, message);
    if (kind == CallKind.view) {
      final words = channel.contains('android_intent') && message.lengthInBytes < 20000 ? _text(message) : '';
      if (words.contains('SET_ALARM') || words.contains('SET_TIMER')) {
        scope.changed(HaleyCalls.sentence('haley/clock_commands', 'setAlarm'));
      } else if (words.contains('action.CALL')) {
        scope.changed(HaleyCalls.sentence('haley/phone_commands', 'call'));
      } else {
        HaleyUndo.instance.moved();
      }
      return _inner.send(channel, message);
    }
    final MethodCall call;
    try {
      call = message.lengthInBytes < 20000 ? _codec.decodeMethodCall(message) : MethodCall(method!);
    } on Object {
      return _inner.send(channel, message); // not words this door knows: untouched
    }
    if (_onlyLooks(channel, call)) return _inner.send(channel, message);
    if (kind == null) debugPrint('Haley undo: $channel ${call.method} is not listed');
    final read = HaleyCalls.paired['$channel ${call.method}']?.of(call.arguments);
    final before = read == null ? null : _ask(channel, read.read, read.ask);
    HaleyUndo.instance.marks++; // a change went out: whoever asks whether something was done sees it
    final sent = _inner.send(channel, message);
    return sent == null ? null : _answered(sent, scope, channel, call, read, before);
  }

  /// The answer goes on once this change is filed, so a way back the feature leaves itself comes
  /// after it in the list, and "undo" runs that one first.
  Future<ByteData?> _answered(Future<ByteData?> sent, UndoScope scope, String channel, MethodCall call, PhoneState? read, Future<Object?>? before) async {
    final reply = await sent;
    try {
      await _after(scope, channel, call, read, before, reply).timeout(const Duration(seconds: 2));
    } on Object {
      // Undo is never a reason for the change itself to fail.
    }
    return reply;
  }

  Future<void> _after(UndoScope scope, String channel, MethodCall call, PhoneState? read, Future<Object?>? before, ByteData? reply) async {
    if (!_worked(reply)) return;
    if (call case MethodCall(method: 'setTorch', arguments: {'enable': final bool on})) {
      HaleyUndo.instance.file(scope, () => _torch(channel, !on));
      return;
    }
    if (channel == 'haley/office' && call.method == 'uno') {
      // The edit's own session: its undo goes back only in that document, never the current one.
      final session = (call.arguments as Map?)?['sessionId'];
      if (session is! int || session <= 0) return scope.changed(HaleyCalls.sentence(channel, call.method));
      HaleyUndo.instance.file(scope, () => _edit('Undo', session));
      return;
    }
    final was = await before;
    final now = read == null || was == null ? null : await _ask(channel, read.read, read.ask);
    if (read == null || was == null || now == null) return scope.changed(HaleyCalls.sentence(channel, call.method));
    if (!read.same(now, was)) HaleyUndo.instance.file(scope, () => _putBack(channel, call.method, read, was, now, quiet: scope.byHand > 0));
  }

  static bool _onlyLooks(String channel, MethodCall call) {
    final a = call.arguments;
    if (channel == 'haley/adb' || channel == 'shizuku_api') return HaleyCalls.looks('${a is Map ? a['command'] : a}');
    if (a is! Map) return false;
    if (call.method == 'uno') return RegExp(r'^\.uno:(?:Go|Next|Previous|Undo$|Redo$|Zoom|Select|Page(?:Up|Down))').hasMatch('${a['command']}');
    return call.method == 'timerNote' && (a['want'] == 'look' || a['want'] == 'find') || call.method == 'volume' && a['action'] == 'read' || call.method == 'ringer' && a['mode'] == 'read';
  }

  Future<Object?> _ask(String channel, String method, [Object? args]) async {
    try {
      final r = await _inner.send(channel, _codec.encodeMethodCall(MethodCall(method, args)));
      return r == null ? null : _codec.decodeEnvelope(r);
    } on Object {
      return null;
    }
  }

  /// The editor keeps its own steps, one for each edit.
  Future<Undone> _edit(String step, int session) async {
    final r = await _ask('haley/office', 'uno', {'command': '.uno:$step', 'args': null, 'sessionId': session});
    if (r is Map && r['status'] == 'STALE_SESSION') return const Undone.gone('That document is closed now, so I left it.');
    if (r is! Map || r['status'] != 'OK') return const Undone.failed('The document did not let me undo that.');
    return Undone.done(step == 'Undo' ? 'That edit is undone.' : 'That edit is back.', redo: () => _edit(step == 'Undo' ? 'Redo' : 'Undo', session));
  }

  Future<Undone> _torch(String channel, bool on) async => await _ask(channel, 'setTorch', {'enable': on}) == true
      ? Undone.done(on ? 'The flashlight is on again.' : 'The flashlight is off again.', redo: () => _torch(channel, !on))
      : const Undone.failed('I could not switch the flashlight.');

  /// [quiet]: the request has a better way back of its own, which goes first. This one only makes
  /// sure, and has nothing to say about it.
  Future<Undone> _putBack(String channel, String set, PhoneState s, Object to, Object from, {bool quiet = false}) async {
    final now = await _ask(channel, s.read, s.ask);
    if (now != null && s.same(now, to)) return quiet ? const Undone.nothing() : const Undone.gone();
    if (now == null) return Undone.failed('I cannot read that right now, so I left it.');
    if (!s.same(now, from)) return quiet ? const Undone.nothing() : Undone.gone('${s.name} has been changed since, so I left it.');
    await _ask(channel, set, s.args(to));
    final after = await _ask(channel, s.read, s.ask);
    return after != null && s.same(after, to)
        ? Undone.done('${s.name} is back how it was.', redo: () => _putBack(channel, set, s, from, to))
        : Undone.failed('I could not put that back.');
  }

  static String _text(ByteData m) => utf8.decode(m.buffer.asUint8List(m.offsetInBytes, m.lengthInBytes), allowMalformed: true);

  /// The method's name is the first value of a method call; null when the message is not one.
  static String? _name(ByteData m) {
    if (m.lengthInBytes < 2 || m.getUint8(0) != 7) return null;
    final n = m.getUint8(1);
    return n > 250 || m.lengthInBytes < 2 + n ? null : utf8.decode(m.buffer.asUint8List(m.offsetInBytes + 2, n), allowMalformed: true);
  }

  /// Whether the answer says it was done. An error, a plain no or a named refusal changed nothing.
  static bool _worked(ByteData? reply) {
    if (reply == null) return false;
    if (reply.lengthInBytes > 20000) return true;
    Object? r;
    try {
      r = _codec.decodeEnvelope(reply);
    } on Object {
      return false;
    }
    if (r is Map) r = r['status'] ?? r['success'] ?? r['ok'] ?? true;
    if (r is bool) return r;
    if (r is String && RegExp(r'^[A-Z_]{2,}$').hasMatch(r)) return const {'OK', 'LAUNCHED', 'UNSURE', 'DONE'}.contains(r);
    return !(r is String && const {'failed', 'unavailable', 'declined', 'denied', 'cancelled'}.contains(r));
  }
}
