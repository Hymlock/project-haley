// Every setting of Haley's own, by voice (owner, Dec 12: "I know there's a standing order to make
// sure everything that's implemented has full voice pathing"). One list: what a setting is called,
// how it is read, how it is set. Turning on and off, a number, a choice and "is it on?" are the same
// for all of them, and the undo doors take any of it back (haley_undo_doors.dart).
//
// A switch on a settings screen whose name is not answered here fails test/haley_own_settings_test.dart.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_bubble.dart';
import 'haley_approvals.dart';
import 'haley_experience.dart';
import 'haley_intercepts.dart' show HaleyTurnResult;
import 'haley_notification_digest.dart';
import 'haley_otp.dart';
import 'haley_personality_growth.dart';
import 'haley_photo_search.dart';
import 'haley_engine.dart';
import 'haley_nearby.dart';
import 'haley_phrasing.dart';
import 'haley_recording_notes.dart';
import 'haley_sensor_catalog.dart';
import 'haley_sensor_gate.dart';
import 'haley_shell.dart';
import 'haley_undo.dart';
import 'haley_wake_training.dart';
import 'personality_service.dart';
import 'settings_service.dart';
import 'system_control_service.dart';
import 'haley_questions.dart';

/// Said to the owner instead of changing anything.
class OwnRefusal implements Exception {
  const OwnRefusal(this.say);
  final String say;
}

/// One setting. Its value is a bool, a number or the name of a choice.
class OwnSetting {
  const OwnSetting(this.id, this.name, this.names,
      {required this.read, required this.write, this.choices = const {}, this.range, this.unit = '', this.many = false, this.sealed = false, this.needs, this.tell});

  /// Fixed: never reused for something else.
  final String id;

  /// How she says it.
  final String name;

  /// What the owner may call it, in plain lower case.
  final List<String> names;

  /// The value now; null when it cannot be read here.
  final Future<Object?> Function() read;
  final Future<void> Function(Object value) write;

  /// Spoken words for a named choice. Empty: on and off.
  final Map<String, String> choices;

  /// A number is taken within these.
  final (int, int)? range;
  final String unit;

  /// "Meeting reminders are on."
  final bool many;

  /// Kept where the undo doors do not look: its way back is left here.
  final bool sealed;

  /// What has to be so before it can be on: why not, or null.
  final Future<String?> Function()? needs;

  /// Her own words for a value; null uses the usual ones.
  final String Function(Object value)? tell;

  String say(Object v, {bool already = false}) =>
      tell?.call(v) ?? (v is bool ? '$name ${many ? 'are' : 'is'} ${already ? 'already ' : ''}${v ? 'on' : 'off'}.' : '$name is set to $v.');
}

/// What was asked of one setting: a value, or only how it stands. [unclear]: a value she does not have.
class OwnAsk {
  const OwnAsk(this.setting, this.value, {this.ask = false, this.unclear = false});
  final OwnSetting setting;
  final Object? value;
  final bool ask, unclear;
}

class HaleyOwnSettings {
  HaleyOwnSettings._();
  static final instance = HaleyOwnSettings._();

  static const _voice = MethodChannel('com.local.haley/local_voice');
  static const _writing = MethodChannel('haley/writing_tools');

  /// Whether the wake card is over a locked phone: nothing is changed there.
  static bool Function() locked = () => false;

  // ---- the kinds of row -------------------------------------------------------------------

  static Future<SharedPreferences> _prefs() async {
    final p = await SharedPreferences.getInstance();
    await p.reload(); // her other engine may have written it
    return p;
  }

  static Future<HaleyEngineNow> _engine() async => await HaleyEngine.now() ?? (throw const OwnRefusal('I could not read the offline engine settings.'));

  static String? _why;

  static final List<OwnSetting> engine = [
    OwnSetting('engine_cores', 'My offline engine', const ['engine cores', 'offline engine cores', 'processor cores', 'cores', 'threads', 'chat cores', 'offline cores'],
        range: (1, 16),
        tell: (v) => 'My offline engine uses $v cores.',
        read: () async {
          final n = await HaleyEngine.now();
          return n == null ? null : (n.cores == 0 ? n.usual : n.cores);
        },
        write: (v) async {
          final n = await _engine();
          if ((v as int) > n.most) throw OwnRefusal('This phone has ${n.most} cores, so I can use at most ${n.most}.');
          await HaleyEngine.setCores(v);
        }),
    OwnSetting('engine_context', 'My offline context', const ['offline context', 'context length', 'context size', 'context window', 'chat context', 'engine context', 'context'],
        range: (1024, 8192),
        tell: (v) => 'My offline context is $v tokens.${_why == null ? '' : ' But right now $_why.'}',
        read: () async {
          final n = await HaleyEngine.now();
          _why = n?.fallback;
          return n?.context;
        },
        write: (v) async {
          final n = await _engine();
          if (!n.tunable) throw const OwnRefusal('This build needs an updated offline engine to change the context.');
          if (!n.sizes.contains(v)) throw OwnRefusal('Choose ${n.sizes.join(', ')} tokens for the offline context.');
          await HaleyEngine.setContext(v as int);
        }),
    OwnSetting('engine_temperature', 'My offline answer temperature', const ['answer temperature', 'offline temperature', 'chat temperature', 'engine temperature', 'model temperature', 'creativity'],
        range: (0, 10),
        tell: (v) => 'My offline answer temperature is ${((v as int) / 10).toStringAsFixed(1)}.',
        read: () async => (await HaleyEngine.now())?.temperature,
        write: (v) async {
          final n = await _engine();
          if (!n.tunable) throw const OwnRefusal('This build needs an updated offline engine to change the temperature.');
          await HaleyEngine.setTemperature(v as int);
        }),
  ];

  /// A switch kept as a plain preference.
  static OwnSetting _pref(String key, bool otherwise, String name, List<String> names, {bool many = false, Future<String?> Function()? needs, Future<void> Function(bool on)? write}) =>
      OwnSetting(key, name, names,
          many: many,
          needs: needs,
          read: () async => (await _prefs()).getBool(key) ?? otherwise,
          write: (v) async => write != null ? await write(v == true) : await (await _prefs()).setBool(key, v == true));

  /// A switch the phone side keeps, read and set by the calls the Wake settings page uses.
  static OwnSetting _native(String get, String set, String name, List<String> names, {String? notHere}) => OwnSetting(get, name, names,
      read: () async {
        final now = await _voice.invokeMethod<Object?>(get);
        return now is Map ? now['on'] : now;
      },
      write: (v) async {
        final now = await _voice.invokeMethod<Object?>(get);
        if (v == true && now is Map && (now['available'] == false || now['allowed'] == false)) throw OwnRefusal(notHere!);
        await _voice.invokeMethod<Object?>(set, v == true);
      });

  /// One of the conditions of listening on after a reply.
  static OwnSetting _follow(String key, String name, List<String> names) => OwnSetting('follow_$key', name, names,
      read: () async => (await _voice.invokeMethod<Map<Object?, Object?>>('followUp'))?[key],
      write: (v) async => _voice.invokeMethod<Object?>('setFollowUp', {key: v}));

  /// One group of the sensor record. Android's own permission is asked on her screen only.
  static OwnSetting _sensor(HaleySensorGroup g, String name, List<String> names, {Permission? needs, String? called}) =>
      _pref(g.preferenceKey, false, name, names, write: (on) async {
        if (on && needs != null && !await needs.isGranted) {
          throw OwnRefusal('$name needs the $called permission first. Turn it on in Permissions, under Sensor record.');
        }
        final settings = await _live();
        await settings.setSensorAllowed(g, on);
        try {
          await const MethodChannel('haley/sensor_record').invokeMethod<void>('arm');
        } on Object {
          // Armed again at the next start.
        }
      });

  static Future<void> _armSensors() async {
    try {
      await const MethodChannel('haley/sensor_record').invokeMethod<void>('arm');
    } on Object {
      // Armed again at the next start.
    }
  }

  /// One stream's own switch, under its group's. Kept as "off" so that everything is on with its group until he says otherwise.
  static OwnSetting _stream(SensorEntry e) {
    final low = plain(e.label);
    return OwnSetting(e.offKey, 'The ${e.label.toLowerCase()} readings', ['$low readings', '$low reading', 'readings of $low'],
        read: () async => !((await _prefs()).getBool(e.offKey) ?? false),
        write: (v) async {
          await (await _prefs()).setBool(e.offKey, v != true);
          await _armSensors();
        });
  }

  static OwnSetting _personality(String id, String name, List<String> names, Map<String, String> choices, Enum Function(PersonalityService p) now,
          Future<void> Function(PersonalityService p, String v) set) =>
      OwnSetting(id, name, names, choices: choices, read: () async {
        await _prefs();
        await PersonalityService.instance.reload();
        return now(PersonalityService.instance).name;
      }, write: (v) => set(PersonalityService.instance, '$v'));

  // ---- the list ---------------------------------------------------------------------------

  static final OwnSetting followUp = OwnSetting('followUp', 'Listening after a reply', const [
    'automatic listening', 'automatic listening time', 'auto listening', 'listening time', 'listening window', 'listening after a reply',
    'listening after replies', 'follow up listening', 'follow up listening time', 'follow up time', 'follow up window', 'follow up',
    'listening time after a reply', 'keep listening after a reply',
  ], choices: const {'automatic': 'AUTOMATIC', 'auto': 'AUTOMATIC', 'automatically': 'AUTOMATIC'}, range: (3, 30), unit: 'seconds', read: () async {
    final f = await _voice.invokeMethod<Map<Object?, Object?>>('followUp');
    if (f == null) return null;
    final seconds = (f['seconds'] as num?)?.round() ?? 8;
    return switch (f['mode']) { 'OFF' => false, 'FIXED' => seconds, 'AT_LEAST' => 'AT_LEAST $seconds', _ => 'AUTOMATIC' };
  }, write: (v) async {
    await _voice.invokeMethod<Object?>('setFollowUp', switch (v) {
      false => {'mode': 'OFF'},
      final int s => {'mode': 'FIXED', 'seconds': s},
      final String s when s.startsWith('AT_LEAST ') => {'mode': 'AT_LEAST', 'seconds': int.parse(s.substring(9))},
      _ => {'mode': 'AUTOMATIC'},
    });
  }, tell: (v) => switch (v) {
        false => 'I stop listening after each reply now. Say my name for every request.',
        final int s => 'I keep listening for $s seconds after each reply.',
        final String s when s.startsWith('AT_LEAST ') => 'I keep listening for at least ${s.substring(9)} seconds after each reply, and longer when I learn you need it.',
        _ => 'I keep listening after each reply, and I learn how long by myself.',
      });

  static final List<OwnSetting> all = [
    // The offline engine: read back and changed like any other setting (owner, Dec 14: "what are
    // my engine cores set to?" went to her memory because these were not settings).
    ...engine,
    // Listening
    followUp,
    OwnSetting('bubble', 'The floating Haley bubble', const ['floating haley bubble', 'floating bubble', 'haley bubble', 'bubble over other apps'],
        read: HaleyBubble.instance.look,
        needs: () async => await HaleyBubble.instance.allowed() ? null : 'Allow Display over other apps in my Permissions first.',
        write: (v) async => HaleyBubble.instance.change(v == true)),
    _follow('unlocked', 'Listening on only while unlocked', const ['only while unlocked', 'listening only while unlocked', 'listen only while unlocked']),
    _follow('quiet', 'Listening on only when nothing is playing', const ['only when nothing is playing', 'listening only when nothing is playing', 'listen only when nothing is playing']),
    _follow('working', 'A separate listening time while cards are open', const ['separate time while cards are open', 'separate listening time', 'separate listening time while cards are open']),
    _native('lockedWake', 'setLockedWake', 'Listening while locked', const ['listen while locked', 'listening while locked', 'lock screen listening', 'listening on the lock screen', 'wake while locked']),
    _native('bargeIn', 'setBargeIn', 'Interrupting me by talking',
        const ['let me interrupt haley by talking', 'interrupting', 'interrupting you', 'interruptions', 'talking over you', 'barge in', 'interrupting you by talking', 'interrupt by talking']),
    _native('softwareEcho', 'setSoftwareEcho', 'Cleaning your voice in software',
        const ['clean my voice in software', 'software echo', 'software echo canceller', 'software echo cancellation', 'echo canceller', 'echo cancelling', 'echo cancellation', 'voice cleaning'],
        notHere: 'This build has no software echo canceller.'),
    _native('playbackSound', 'setPlaybackSound', 'Sound removal',
        const ['remove what the phone is playing', 'removing what the phone is playing', 'sound removal', 'playback sound removal', 'hearing past the music', 'music removal'],
        notHere: 'This phone cannot take its own sound out of my microphone.'),
    _native('edgeGlow', 'setEdgeGlow', 'The edge glow', const ['edge glow', 'glow', 'edge light', 'edge lighting', 'glowing edges', 'screen glow', 'edge glow while haley listens or works']),
    _native('backgroundTools', 'setBackgroundTools', 'Using my tools without opening Haley', const ['use my tools without opening haley', 'background tools', 'using your tools without opening haley']),
    _native('processorOnly', 'setProcessorOnly', 'Thinking on the processor only',
        const ['thinking on the processor only', 'think on the processor only', 'processor only', 'processor only mode', 'staying off the graphics chip']),
    _native('closeApps', 'setCloseApps', 'Really closing apps', const ['really close apps when i say close', 'really close apps', 'really closing apps', 'closing apps'],
        notHere: 'To really close apps I need Haley Screen Control or my shell, and both are off in Permissions.'),
    OwnSetting('wakeLearning', 'Learning your wake word', const ['learn my wake word from use', 'wake word learning', 'learning my wake word', 'wake word training', 'learn my wake word'],
        read: () async {
      final s = await HaleyWakeTraining.status();
      return s == null ? null : s.on && !s.paused;
    }, write: (v) async {
      // Off on her page erases what she learned. By voice nothing is erased: she only stops.
      await HaleyWakeTraining.act(v == true ? 'on' : 'pause');
    }, sealed: true, tell: (v) => v == true
            ? 'I am learning how you say your wake word. I keep short recordings of wakes on this phone to learn from; you can delete them under Wake phrase, Training, Statistics.'
            : 'I am not learning your wake word now, and I keep no new recordings of wakes. What I learned before is kept.'),

    // Online and privacy
    _pref('haley_online_allowed', false, 'Online features', const ['online features', 'online mode', 'online', 'online access', 'going online', 'internet features'],
        many: true, write: (on) async => (await _live()).setOnlineAllowed(on)),
    _pref('local_first_privacy_mode', false, 'Privacy mode', const ['local first privacy mode', 'privacy mode', 'local first', 'local first mode', 'local only mode'],
        write: (on) async => (await _live()).setLocalFirstPrivacyMode(on)),
    _pref('confirm_risky_actions', true, 'Asking before sensitive actions',
        const ['ask before sensitive actions', 'permission confirmation for sensitive actions', 'confirmation for sensitive actions', 'asking before sensitive actions', 'sensitive action confirmation']),

    // What she says by herself
    _pref('jarvis_auto_speak_enabled', false, 'Speaking up by myself',
        const ['speak up on her own', 'speaking up on your own', 'autonomous proactive voice prompts', 'proactive voice prompts', 'proactive prompts', 'speaking up by yourself', 'talking by yourself', 'speaking on your own', 'talking on your own']),
    _pref('proactive_voice_confirmation_enabled', true, 'Hands-free confirmation', const ['answer her by voice', 'answering you by voice', 'hands free voice confirmation', 'hands free confirmation']),
    _pref('proactive_night_mode_prompt', false, 'The night mode prompt', const ['night mode question', 'night mode auto speak', 'night mode prompt', 'night mode reminder'],
        write: (on) async => (await _live()).setProactiveNightModePrompt(on)),
    _pref('proactive_study_prompt', false, 'The study prompt', const ['study and focus question', 'study and focus protocol prompt', 'study prompt', 'focus prompt', 'study reminder'],
        write: (on) async => (await _live()).setProactiveStudyPrompt(on)),
    _pref('proactive_meeting_reminders', false, 'Meeting reminders', const ['meeting and calendar reminders', 'upcoming meeting and calendar reminders', 'meeting reminders', 'calendar reminders', 'upcoming meeting reminders'], many: true,
        write: (on) async => (await _live()).setProactiveMeetingReminders(on)),
    _pref('proactive_task_reminder_prompt', false, 'The task review', const ['remaining tasks review', 'task review', 'remaining tasks reminder', 'task reminder prompt'],
        write: (on) async => (await _live()).setProactiveTaskReminderPrompt(on)),
    _pref('proactive_morning_briefing_prompt', false, 'The morning briefing', const ['morning briefing routine', 'automatic morning briefing', 'morning briefing prompt', 'morning briefing'],
        write: (on) async => (await _live()).setProactiveMorningBriefingPrompt(on)),
    _pref('proactive_battery_alert', false, 'The low battery warning', const ['low battery telemetry warning', 'low battery warning', 'low battery alert', 'battery warning', 'battery alert'],
        write: (on) async => (await _live()).setProactiveBatteryAlert(on)),
    _pref('proactive_charging', false, 'The charging announcement', const ['charging announcement', 'charging announcements', 'charger announcement', 'power connected announcement'],
        write: (on) async => (await _live()).setProactiveCharging(on)),
    _pref('proactive_greeting', false, 'The daily greeting', const ['daily greeting', 'greeting me', 'greeting when i open you', 'opening greeting'],
        write: (on) async => (await _live()).setProactiveGreeting(on)),
    _pref('proactive_commute_enabled', false, 'Commute and traffic warnings', const ['proactive commute and traffic warnings', 'commute warnings', 'traffic warnings', 'commute and traffic warnings'], many: true,
        write: (on) async => (await _live()).setProactiveCommuteEnabled(on)),

    // How she is
    _personality('personality_archetype', 'My personality', const ['personality', 'personality style', 'character'], const {
      'jarvis': 'jarvis', 'haley': 'jarvis', 'british': 'jarvis', 'companion': 'companion', 'friend': 'companion', 'friendly': 'companion', 'warm': 'companion',
      'cyberpunk': 'cyberpunk', 'cyber': 'cyberpunk', 'edgy': 'cyberpunk', 'executive': 'executive', 'exec': 'executive', 'concise': 'executive',
    }, (p) => p.archetype, (p, v) => p.setArchetype(PersonalityArchetype.values.byName(v))),
    _personality('personality_formality', 'My formality', const ['formality', 'formality level', 'tone'], const {'casual': 'casual', 'balanced': 'balanced', 'normal': 'balanced', 'formal': 'formal'},
        (p) => p.formality, (p, v) => p.setFormality(FormalityLevel.values.byName(v))),
    _personality('personality_humor', 'My humor', const ['humor', 'humour', 'humor level', 'humour level', 'jokes'],
        const {'off': 'none', 'none': 'none', 'on': 'subtle', 'subtle': 'subtle', 'low': 'subtle', 'high': 'high'}, (p) => p.humor, (p, v) => p.setHumor(HumorLevel.values.byName(v))),
    _pref('personality_emotional_awareness', true, 'Sensing your mood', const ['notice how i feel', 'noticing how i feel', 'emotional intelligence and sensing', 'emotional awareness', 'emotional intelligence', 'mood sensing', 'sensing my mood'],
        write: (on) => PersonalityService.instance.setEmotionalAwarenessEnabled(on)),
    _pref('growth_learn_told_v1', true, 'Learning from what you tell me', const ['learn from what you tell her', 'learning from what i tell you', 'learn from what i tell you'],
        write: (on) => HaleyPersonalityGrowth.instance.setLearnFromWhatYouTellMe(on)),
    _pref('growth_learn_patterns_v1', true, 'Learning from everyday conversation', const ['learn from everyday conversation', 'learning from everyday conversation', 'learning from conversation', 'learning from our conversations'],
        write: (on) => HaleyPersonalityGrowth.instance.setLearnFromPatterns(on)),
    _pref('haley_short_answers', false, 'Short answers', const ['short answers', 'short replies', 'shorter answers', 'brief answers', 'brief replies', 'spoken summaries', 'summaries', 'summarized answers', 'short spoken answers'],
        write: (on) => HaleyPhrasing.instance.setShortAnswers(on)),
    _pref('haley_speech_variety_v1', true, 'Saying things in varied ways', const ['say things in varied ways', 'saying things in varied ways', 'varied wording', 'varied phrasing', 'speech variety'],
        write: (on) => HaleyPhrasing.instance.setEnabled(on)),
    OwnSetting('haley_experience', 'Learning your choices', const ['learn my choices', 'learning my choices', 'choice learning', 'remembering my choices'],
        read: () async => !await HaleyExperience.instance.paused, write: (v) async => HaleyExperience.instance.setPaused(v != true), sealed: true),

    // What she may do
    _pref(SystemControlService.directCallsKey, false, 'Placing calls directly', const ['place calls directly', 'direct calls', 'direct calling', 'placing calls directly']),
    _pref(HaleyNotificationDigest.keyOn, false, 'The notification digest', const ['notification digest', 'notifications digest'], write: (on) => HaleyNotificationDigest.instance.setOn(on)),
    _pref(HaleyOtp.keyType, false, 'Typing codes', const ['2fa auto type', 'two factor auto type', 'code typing', 'typing codes', 'typing security codes'], write: (on) => HaleyOtp.instance.setOn(on)),
    _pref(HaleyOtp.keyAuto, false, 'Typing codes automatically', const ['type codes automatically', 'typing codes automatically', 'automatic code typing'],
        needs: () async => (await _prefs()).getBool(HaleyOtp.keyType) == true ? null : 'Turn on typing codes first, then I can do it automatically.',
        write: (on) => HaleyOtp.instance.setAuto(on)),
    OwnSetting(HaleyPhotoSearch.keyOn, 'Photo search', const ['photo search', 'picture search', 'searching my photos'],
        read: () => HaleyPhotoSearch.instance.on(), write: (v) => HaleyPhotoSearch.instance.setOn(v == true), sealed: true),
    _pref(HaleyNearby.switchKey, false, 'Looking for devices on your home network',
        const ['devices on my home network', 'home network devices', 'looking for devices on my home network', 'devices on the home network'], write: (on) => HaleyNearby.instance.setOn(on)),
    _pref(HaleyRecordingNotes.keyOn, HaleyRecordingNotes.defaultOn, 'Making notes from recordings', const ['recording notes', 'notes from recordings']),
    _pref('haley_online_sees_turns', false, 'Online chat following the conversation',
        const ['share our conversation with the online model', 'sharing our conversation with the online model', 'online chat following the conversation'],
        write: (on) async => (await _live()).setOnlineSeesConversation(on)),
    _pref('haley_phone_sounds_allowed', false, 'Changing ringtone and alarm sounds', const ['ringtone and alarm sounds', 'setting ringtones', 'changing ringtones', 'ringtone changes'],
        write: (on) async => (await _live()).setPhoneSoundsAllowed(on)),
    _pref('haley_timer_gestures', false, 'Shaking or flipping to stop a timer',
        const ['shake or flip to stop a timer', 'shake to stop', 'shake to stop a timer', 'flip to stop', 'flip to stop a timer', 'flip to silence', 'flip to silence a timer', 'timer gestures', 'shaking to stop a timer']),
    _pref('jarvis_workflows_enabled', true, 'Saved workflows', const ['saved workflows', 'workflows'], many: true),
    OwnSetting('haley_skill_shell', 'My shell route', const ['shell route', 'shell', 'using your shell'], read: HaleyShell.on, write: (v) => HaleyShell.turn(v == true)),
    _pref('haley_install_apps', true, 'Installing app files', const ['installing app files', 'install apps', 'app installs', 'installing apps']),
    _pref('haley_file_drop', false, 'File drop from my computer', const ['file drop', 'file drop from my computer', 'receiving files from my computer']),
    OwnSetting('writing_tools', 'Writing tools in other apps', const ['writing tools in other apps', 'writing tools'],
        many: true, read: () => _writing.invokeMethod<bool>('get'), write: (v) async => _writing.invokeMethod<bool>('set', {'on': v == true})),

    // The sensor record
    _sensor(HaleySensorGroup.environment, 'The light, pressure and temperature record', const ['light air pressure and temperature', 'environment record', 'environment recording', 'light pressure and temperature record']),
    _sensor(HaleySensorGroup.battery, 'The battery record', const ['battery', 'battery record', 'battery recording', 'battery logging']),
    _sensor(HaleySensorGroup.motion, 'The movement record', const ['movement and heading', 'movement record', 'motion record', 'movement recording', 'motion recording']),
    _sensor(HaleySensorGroup.stepTracking, 'The step record', const ['steps', 'step record', 'step tracking', 'step recording', 'step counting'], needs: Permission.activityRecognition, called: 'Physical activity'),
    _sensor(HaleySensorGroup.nearbyRadios, 'The nearby Wi-Fi and Bluetooth record', const ['nearby wi fi and bluetooth', 'nearby wi fi and bluetooth record', 'nearby devices record'],
        needs: Permission.locationWhenInUse, called: 'Location'),
    _sensor(HaleySensorGroup.soundEvents, 'Sound recognition while wake listening runs', const ['sound events', 'sound recognition']),
    _sensor(HaleySensorGroup.healthConnect, 'Health Connect steps', const ['health connect', 'imported steps']),
    _sensor(HaleySensorGroup.uwbRanging, 'The UWB record', const ['uwb', 'uwb record', 'ultra wideband record']),
    _sensor(HaleySensorGroup.preciseLocation, 'The place and speed record', const ['place and speed', 'place and speed record', 'location record', 'location recording', 'place record'],
        needs: Permission.locationWhenInUse, called: 'Location'),
    _sensor(HaleySensorGroup.phoneState, 'The screen and storage record', const ['screen and storage record', 'phone state record', 'screen and storage']),
    for (final e in SensorCatalog.entries)
      if (e.shown) _stream(e),
    _pref(SensorCatalog.pausedKey, false, 'The sensor recording pause', const ['sensor recording pause', 'sensor pause', 'pause on the sensor record', 'pause on sensor recording'],
        write: (on) async {
      await (await _prefs()).setBool(SensorCatalog.pausedKey, on);
      await _armSensors();
    }),
    _pref('haley_sensor_notice', false, 'One sensor notice a day', const ['sensor notice', 'sensor notices', 'sensor findings offer', 'daily sensor notice', 'one sensor notice a day'],
        write: (on) async => (await _live()).setSensorNoticeAllowed(on)),
  ];

  static Future<SettingsService> _live() async {
    final s = SettingsService.instance;
    await s.reloadFlags();
    return s;
  }

  /// What opens something up: the value, and what that means. Read back first, and done on a yes
  /// (or at once where the owner said not to be asked). The other way round is always at once.
  static const loosens = <String, (bool, String)>{
    'confirm_risky_actions': (false, 'That stops me asking before I send, delete or spend.'),
    SystemControlService.directCallsKey: (true, 'Then I place a call as soon as you ask, without the dialer first.'),
    HaleyOtp.keyAuto: (true, 'Then I type security codes by myself when they arrive.'),
    'haley_online_allowed': (true, 'Then I can use the internet and your connected services.'),
    'haley_timer_gestures': (true, 'This lets you flip or shake the phone to stop Haley’s ringing timers. It won’t silence calls or other apps.'),
    'haley_skill_shell': (true, 'Then I can change phone settings through the shell.'),
    'local_first_privacy_mode': (false, 'Then I can use connected services again when online features are on.'),
  };

  /// The "don't ask again" of this one setting (HaleyApprovals.features).
  static String _approval(String id) => id == 'haley_online_allowed' ? 'online.turn_on' : 'settings.$id';

  /// The one question waiting for a yes: the setting by its id, its value, and how long it waits.
  static ({String id, Object value, DateTime until})? _asked;
  static DateTime Function() clock = DateTime.now;
  static bool _answers(String said) {
    if (_asked == null || clock().isAfter(_asked!.until)) return false;
    return HaleyReply.read(said) != null;
  }



  /// Changed only with the owner's own check on the Permissions page, never by voice alone.
  static const ownCheck = {'buy by saying it twice', 'buying by saying it twice', 'say it twice to buy', 'tap allow for me', 'tapping allow for me', "check it's me", "checking it's me", 'owner check',
    'know my voice', 'knowing my voice', 'voice id'};

  // ---- what was said ----------------------------------------------------------------------

  static final Map<String, OwnSetting> _byName = {for (final s in all) for (final n in s.names) n: s};

  /// Names that also mean something on the phone or in talk: hers only with "your" or "Haley's".
  static const _hersOnly = {'battery', 'steps', 'uwb', 'glow', 'shell', 'character', 'tone', 'online', 'jokes', 'closing apps', 'follow up', 'calendar reminders'};

  static String plain(String s) =>
      s.toLowerCase().replaceAll('’', "'").replaceAll('&', ' and ').replaceAll(RegExp(r"[^a-z0-9' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  static final _whose = RegExp(r"^(your|haley's|my|the|her) ");

  /// The setting called this, with or without "your", "the" and "setting".
  static OwnSetting? named(String said) {
    final t = plain(said);
    final whose = _whose.firstMatch(t)?[1];
    for (final n in {t, t.replaceFirst(_whose, '')}) {
      for (final name in {n, n.replaceFirst(RegExp(r' (?:setting|settings|switch|option|feature)$'), '')}) {
        final s = _byName[name];
        if (s != null && (!_hersOnly.contains(name) || whose == 'your' || whose == "haley's")) return s;
      }
    }
    return null;
  }

  static final _lead = RegExp(r"^(?:(?:hey |ok |okay )?haley |please |now |also |and |then |(?:can|could|will|would) you |i(?: want|'d like| would like| need) (?:you )?to |go ahead and )+");
  static final _trail = RegExp(r'(?: (?:please|now|for me|thanks|thank you|haley|again))+$');
  static final _flipFirst = RegExp(r'^(?:turn|switch) (on|off) (.+)$');
  static final _flipLast = RegExp(r'^(?:turn|switch|set|put) (.+?) (?:to )?(on|off)$');
  static final _able = RegExp(r'^(enable|disable|activate|deactivate) (.+)$');
  static final _set = RegExp(r'^(?:set|change|make|put|switch|turn|adjust|raise|lower|increase|decrease|extend|shorten) (.+)$');
  static final _asks = RegExp(r"^(?:is|are) (.+?) (?:turned |switched |set )?(?:on|off|enabled|disabled)$|^what(?: is|'s| are) (.+?) set (?:to|at)$|^how (?:is|are) (.+?) set$");
  static final _listenFor = RegExp(
      r'^(?:keep )?listen(?:ing)? (?:for )?(at least )?([a-z0-9 ]+?) seconds? after (?:(?:a|your|each|every|you) )*(?:reply|replies|answers?|answering|talk|talking|speak|speaking)$');
  static const _count = {
    'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11, 'twelve': 12, 'thirteen': 13,
    'fourteen': 14, 'fifteen': 15, 'sixteen': 16, 'seventeen': 17, 'eighteen': 18, 'nineteen': 19, 'twenty': 20, 'twenty five': 25, 'thirty': 30, 'forty five': 45, 'sixty': 60,
  };

  /// The order without its politeness. [whole] keeps the end, where a name may have "for me" in it.
  static String _core(String said, {bool whole = false}) {
    var t = plain(said), was = '';
    // "Please set ... please please": said twice by the owner, taken once.
    while (t != was) {
      was = t;
      t = t.replaceFirst(_lead, '');
      if (!whole) t = t.replaceFirst(_trail, '');
    }
    return t.replaceFirstMapped(RegExp(r'^(set|turn|switch|change) (?:please )+'), (m) => '${m[1]} ');
  }

  static OwnAsk? parse(String said) {
    if (said.length > 160) return null;
    return _parse(_core(said, whole: true)) ?? _parse(_core(said));
  }

  static final _letTalkOver = RegExp(r'^let me (?:interrupt|talk over|cut off) (?:you|haley)$');
  static final _noTalkOver = RegExp(r"^(?:stop (?:interrupting|hearing) yourself|stop cutting yourself off|(?:don't|do not) let me (?:interrupt|talk over) you)$");

  static final _shortOnes = RegExp(r"^(?:keep (?:your |all )?(?:answers|replies) (?:short|brief)|(?:always )?(?:give|use|start giving)(?: me)? (?:short|brief|shorter)(?: spoken)? (?:answers|replies)(?: from now on)?|answer (?:me )?(?:briefly|in short) from now on)$");
  static final _fullOnes = RegExp(r"^(?:(?:always )?(?:give|use|go back to)(?: me)?(?: giving me)? (?:full|long|longer|complete|whole)(?: spoken)? (?:answers|replies)(?: from now on| again)?|(?:stop|don't|do not|quit) (?:shortening|summarizing|summarising|cutting off|cutting)(?: off)?(?: your| my| the)? (?:answers|replies)|turn on full answers|(?:always )?answer (?:me )?in full(?: from now on)?)$");

  static OwnAsk? _parse(String t) {
    if (_shortOnes.hasMatch(t)) return _flip('short answers', true);
    if (_fullOnes.hasMatch(t)) return _flip('short answers', false);
    if (_letTalkOver.hasMatch(t)) return _flip('barge in', true);
    if (_noTalkOver.hasMatch(t)) return _flip('barge in', false);
    var m = _listenFor.firstMatch(t);
    if (m != null) return _valued(followUp, '${m[1] ?? ''}${m[2]}');
    m = _flipFirst.firstMatch(t);
    if (m != null) return _flip(m[2]!, m[1] == 'on');
    m = _able.firstMatch(t);
    if (m != null) return _flip(m[2]!, m[1] == 'enable' || m[1] == 'activate');
    m = _flipLast.firstMatch(t);
    if (m != null) return _flip(m[1]!, m[2] == 'on');
    m = _asks.firstMatch(t);
    if (m != null) {
      final s = named(m[1] ?? m[2] ?? m[3]!);
      return s == null ? null : OwnAsk(s, null, ask: true);
    }
    m = _set.firstMatch(t);
    if (m == null) return null;
    // The longest name wins; what is left after it is the value.
    final words = m[1]!.split(' ');
    for (var n = words.length - 1; n > 0; n--) {
      final s = named(words.take(n).join(' '));
      if (s != null) return _valued(s, words.skip(n).join(' ').replaceFirst(RegExp(r'^(?:back )?(?:to|at|for|be|as)(?: be)? '), ''));
    }
    return null;
  }

  static OwnAsk? _flip(String name, bool on) {
    final s = named(name);
    if (s == null) return null;
    // On means automatic for listening on: how long is hers to learn.
    if (s == followUp) return OwnAsk(s, on ? 'AUTOMATIC' : false);
    if (s.choices.isEmpty) return OwnAsk(s, on);
    final v = s.choices[on ? 'on' : 'off'];
    return OwnAsk(s, v, unclear: v == null);
  }

  static OwnAsk _valued(OwnSetting s, String value) {
    final choice = s.choices[value.replaceFirst(RegExp(r'^(?:more|a|the) '), '')];
    if (choice != null) return OwnAsk(s, choice);
    final (least, most) = s.range ?? (0, -1);
    final m = RegExp(r'^(at least )?(.+?)(?: seconds?| secs?)?$').firstMatch(value);
    final n = m == null ? null : int.tryParse(m[2]!) ?? _count[m[2]!];
    if (n == null || n < least || n > most) return OwnAsk(s, null, unclear: true);
    return OwnAsk(s, m![1] == null ? n : 'AT_LEAST $n');
  }

  static bool wants(String said) {
    if (_answers(said)) return true;
    _asked = null; // anything else said ends the question: a later yes is not for it
    return _checked(said) || parse(said) != null;
  }

  static bool _checked(String said) {
    for (final t in [_core(said, whole: true), _core(said)]) {
      final name = _flipFirst.firstMatch(t)?[2] ?? _flipLast.firstMatch(t)?[1] ?? _able.firstMatch(t)?[2];
      if (name != null && ownCheck.contains(name)) return true;
    }
    return false;
  }

  // ---- doing it ---------------------------------------------------------------------------

  Future<HaleyTurnResult?> answer(String said) async {
    if (_answers(said)) return _reply(said);
    _asked = null;
    if (_checked(said)) return const HaleyTurnResult('That one can be changed only in Permissions, with your own check.');
    final a = parse(said);
    if (a == null) return null;
    final s = a.setting;
    if (locked()) return const HaleyTurnResult('Unlock your phone to use this private setting. I left it unchanged.');
    if (a.unclear) return HaleyTurnResult(_offer(s));
    return _apply(s, a.value, ask: a.ask);
  }

  /// Asks to turn on the switch [id] that something else needs; a yes turns it on and goes on with [then].
  static String offer(String id, String words, {Future<String?> Function()? then}) {
    _asked = (id: id, value: true, until: clock().add(const Duration(seconds: 60)));
    _then = then;
    return HaleyQuestions.instance.ask('own_settings', words,
        waiting: () => _asked != null && !clock().isAfter(_asked!.until), drop: () => _asked = null);
  }

  static Future<String?> Function()? _then;

  Future<HaleyTurnResult?> _reply(String said) async {
    final q = _asked!;
    _asked = null;
    final then = _then;
    _then = null;
    if (locked()) return const HaleyTurnResult('Unlock your phone to use this private setting. I left it unchanged.');
    if (HaleyReply.isNo(said)) return const HaleyTurnResult('Okay, I left it as it was.');
    final done = await _apply(all.firstWhere((s) => s.id == q.id), q.value, sure: true);
    // "Don't ask again" is kept only once the setting reads as asked, and for this one only.
    if (done?.result?['outcome'] == 'done') {
      if (then != null) return HaleyTurnResult(await then() ?? done!.spoken, result: done!.result);
      await HaleyApprovals.instance.rememberFromAnswer(_approval(q.id), said);
    }
    return done;
  }

  Future<HaleyTurnResult?> _apply(OwnSetting s, Object? value, {bool ask = false, bool sure = false}) async {
    try {
      final now = await s.read();
      if (now == null) return const HaleyTurnResult('I could not read that setting, so I left it alone.');
      if (ask) return HaleyTurnResult(s.say(now));
      final want = value!;
      if (now == want) return HaleyTurnResult(s.say(now, already: true));
      if (want == true) {
        if (await s.needs?.call() case final no?) return HaleyTurnResult(no);
      }
      if (loosens[s.id] case (final bool open, final String means) when open == want && !sure) {
        await HaleyApprovals.instance.refresh();
        if (!HaleyApprovals.instance.isAlways(_approval(s.id))) {
          _then = null;
          _asked = (id: s.id, value: want, until: clock().add(const Duration(seconds: 60)));
          return HaleyTurnResult(HaleyQuestions.instance.ask('own_settings', '$means Shall I?',
              waiting: () => _asked != null && !clock().isAfter(_asked!.until), drop: () => _asked = null, always: _approval(s.id), keeps: true));
        }
      }
      await s.write(want);
      // What she says is what the setting reads now, never what was asked for.
      final after = await s.read();
      if (after != want) return HaleyTurnResult('I could not change that. ${s.say(after ?? now)}');
      if (s.sealed) HaleyUndo.instance.did(() => _back(s, want, now));
      return HaleyTurnResult(s.say(want), result: const {'outcome': 'done'});
    } on OwnRefusal catch (no) {
      return HaleyTurnResult(no.say);
    } on PlatformException {
      return const HaleyTurnResult('I could not change that setting.');
    } on MissingPluginException {
      return const HaleyTurnResult('I could not reach that setting, so I left it alone.');
    }
  }

  /// Puts [was] back while the setting still stands as she left it.
  static Future<Undone> _back(OwnSetting s, Object left, Object was) async {
    if (await s.read() != left) return const Undone.gone();
    await s.write(was);
    if (await s.read() != was) return const Undone.failed('I could not put that back.');
    return Undone.done(s.say(was), redo: () => _back(s, was, left));
  }

  static String _offer(OwnSetting s) {
    if (s.range case (final least, final most)) return '${s.name} can be $least to $most ${s.unit}, at least that long, automatic, or off. I left it unchanged.';
    if (s.choices.isEmpty) return '${s.name} can be on or off. Which do you want?';
    final names = s.choices.values.toSet().toList();
    return '${s.name} can be ${names.take(names.length - 1).join(', ')} or ${names.last}. I left it unchanged.';
  }
}
