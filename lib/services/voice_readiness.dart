// Read-only voice readiness: what Android reports, and what it can not.
//
// The native side (HaleyVoiceReadiness.java) answers 'status' with a fixed
// vocabulary. Anything missing, malformed or unexpected is shown as "can not
// tell", never as ready. Some things can not be checked by any ordinary app;
// they are always listed as not verifiable so the panel never over-claims.
import 'package:flutter/services.dart';

enum ReadinessState { ready, needsAction, unknown, unsupported, notVerifiable }

/// A standard Settings screen the owner may open by tapping; never opened automatically.
enum SettingsTarget {
  assistant,
  appDetails,
  /// Android's sound settings (media volume).
  sound,
  /// Haley's own Wake settings page (opened in the app, not by Android).
  wake,
}

final class ReadinessItem {
  const ReadinessItem(this.id, this.title, this.state, this.detail, [this.settings]);
  final String id;
  final String title;
  final ReadinessState state;
  final String detail;
  final SettingsTarget? settings;
}

/// Injected port: production uses the method channel, tests pass a fake.
abstract interface class VoiceReadinessPort {
  /// Null when this build can not report readiness.
  Future<Map<Object?, Object?>?> status();

  /// Opens a standard Settings screen; false when Android refused or it is unavailable.
  Future<bool> openSettings(SettingsTarget target);
}

final class ChannelVoiceReadinessPort implements VoiceReadinessPort {
  const ChannelVoiceReadinessPort();
  static const _channel = MethodChannel('com.local.haley/voice_readiness');

  @override
  Future<Map<Object?, Object?>?> status() async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('status');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<bool> openSettings(SettingsTarget target) async {
    try {
      return await _channel.invokeMethod<bool>('openSettings', target.name) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

final class VoiceReadiness {
  VoiceReadiness._();

  /// What no ordinary Android app can confirm, listed every time. Everything else on this page
  /// is read from the phone: the wake rows were fixed "not available" text here from Dec 4 until
  /// Dec 30, while background wake was running on the owner's phone (guard test keeps it read).
  static const notVerifiable = [
    ReadinessItem('soundTrigger', 'Hardware wake chip', ReadinessState.notVerifiable,
        'Android does not let ordinary apps check for a low-power wake-word chip.'),
  ];

  static List<ReadinessItem> fromStatus(Map<Object?, Object?>? raw) {
    String? v(String key) {
      final value = raw?[key];
      return value is String ? value : null;
    }

    final known = raw != null && v('schema') == '1';
    String? get(String key) => known ? v(key) : null;
    const cannotTell = 'This build could not report it.';

    final assistant = switch (get('assistantRole')) {
      'selected' => const ReadinessItem('assistant', 'Digital assistant', ReadinessState.ready,
          'Haley is the selected digital assistant app.'),
      'notSelected' => const ReadinessItem('assistant', 'Digital assistant', ReadinessState.needsAction,
          'Another app, or none, is the digital assistant. Choose Haley in Android settings if you want her there.',
          SettingsTarget.assistant),
      'mismatch' => const ReadinessItem('assistant', 'Digital assistant', ReadinessState.needsAction,
          'Android reports the assistant role and the active voice service differently. Check the digital assistant setting.',
          SettingsTarget.assistant),
      'unknown' => const ReadinessItem('assistant', 'Digital assistant', ReadinessState.unknown,
          'Android did not report the digital assistant choice.'),
      _ => const ReadinessItem('assistant', 'Digital assistant', ReadinessState.unknown, cannotTell),
    };

    final permission = switch (get('micPermission')) {
      'granted' => const ReadinessItem('micPermission', 'Microphone permission', ReadinessState.ready,
          'Haley may use the microphone while you have her open.'),
      'denied' => const ReadinessItem('micPermission', 'Microphone permission', ReadinessState.needsAction,
          'Microphone permission is off. You can allow it in Haley\'s app settings.', SettingsTarget.appDetails),
      _ => const ReadinessItem('micPermission', 'Microphone permission', ReadinessState.unknown, cannotTell),
    };

    final hardware = get('micHardware');
    final mute = get('micMute');
    final toggle = get('micPrivacyToggle');
    final ReadinessItem mic;
    if (hardware == 'absent') {
      mic = const ReadinessItem('micAvailable', 'Microphone', ReadinessState.unsupported,
          'Android reports no microphone on this device.');
    } else if (hardware != 'present') {
      mic = const ReadinessItem('micAvailable', 'Microphone', ReadinessState.unknown, cannotTell);
    } else if (mute == 'muted') {
      mic = const ReadinessItem('micAvailable', 'Microphone', ReadinessState.needsAction,
          'Android reports the microphone is muted.');
    } else if (mute == 'notMuted') {
      final suffix = switch (toggle) {
        'stateNotReadable' => ' Android does not tell apps whether the quick-settings microphone block is on.',
        'notOnThisAndroid' || 'notOnThisDevice' => '',
        _ => ' Whether a microphone block is on could not be checked.',
      };
      mic = ReadinessItem('micAvailable', 'Microphone', ReadinessState.ready,
          'Android reports a microphone that is not muted.$suffix');
    } else {
      mic = const ReadinessItem('micAvailable', 'Microphone', ReadinessState.unknown,
          'Android did not report whether the microphone is muted.');
    }

    final bundle = get('voiceBundle');
    final phrase = get('wakePhrase');
    final ReadinessItem voice;
    final ReadinessItem wake;
    if (bundle == 'present') {
      voice = const ReadinessItem('voiceBundle', 'Offline voice', ReadinessState.ready,
          'This build includes Haley\'s offline speech and voice.');
      wake = phrase != null && phrase.isNotEmpty && phrase.length <= 100
          ? ReadinessItem('wakePhrase', 'Wake phrase', ReadinessState.ready,
              'Configured: "$phrase". Checked from settings only; nothing was recorded.')
          : const ReadinessItem('wakePhrase', 'Wake phrase', ReadinessState.unknown,
              'The configured wake phrase could not be read.');
    } else if (bundle == 'absent') {
      voice = const ReadinessItem('voiceBundle', 'Offline voice', ReadinessState.unsupported,
          'This build does not include the offline voice.');
      wake = const ReadinessItem('wakePhrase', 'Wake phrase', ReadinessState.unsupported,
          'Wake phrases need the offline voice build.');
    } else {
      voice = const ReadinessItem('voiceBundle', 'Offline voice', ReadinessState.unknown, cannotTell);
      wake = const ReadinessItem('wakePhrase', 'Wake phrase', ReadinessState.unknown, cannotTell);
    }

    final background = switch (get('backgroundWake')) {
      'listening' => const ReadinessItem('alwaysOn', 'Background wake', ReadinessState.ready,
          'Listening for her name now, with Haley closed or another app in front.'),
      'paused' => const ReadinessItem('alwaysOn', 'Background wake', ReadinessState.needsAction,
          'Paused. Tap Resume in Wake settings, or Start listening on her notification.', SettingsTarget.wake),
      'off' => const ReadinessItem('alwaysOn', 'Background wake', ReadinessState.needsAction,
          'Off. Turn it on in Wake settings to call her with Haley closed.', SettingsTarget.wake),
      'notRunning' => const ReadinessItem('alwaysOn', 'Background wake', ReadinessState.needsAction,
          'On, but not listening right now. Open Wake settings to start it again.', SettingsTarget.wake),
      _ => const ReadinessItem('alwaysOn', 'Background wake', ReadinessState.unknown, cannotTell),
    };

    final listening = get('backgroundWake') == 'listening';
    final locked = switch (get('lockedWake')) {
      'on' when listening => const ReadinessItem('lockedWake', 'Wake while locked', ReadinessState.ready,
          'On. Her name works with the screen off or the phone locked.'),
      'on' => const ReadinessItem('lockedWake', 'Wake while locked', ReadinessState.needsAction,
          'Switched on, but background wake is not listening, so it cannot work yet. Open Wake settings.',
          SettingsTarget.wake),
      'off' => const ReadinessItem('lockedWake', 'Wake while locked', ReadinessState.needsAction,
          'Off. With the screen off or the phone locked she does not hear her name. Turn on Listen while locked in Wake settings if you want that.',
          SettingsTarget.wake),
      _ => const ReadinessItem('lockedWake', 'Wake while locked', ReadinessState.unknown, cannotTell),
    };

    final volume = int.tryParse(get('speechVolume') ?? '');
    final volumeMax = int.tryParse(get('speechVolumeMax') ?? '');
    final ReadinessItem hearing;
    if (volume == null || volumeMax == null || volumeMax <= 0) {
      hearing = const ReadinessItem('audibility', 'Hearing Haley', ReadinessState.unknown,
          'Android did not report the media volume her replies play at.');
    } else if (volume == 0) {
      hearing = const ReadinessItem('audibility', 'Hearing Haley', ReadinessState.needsAction,
          'Media volume is at zero, so her spoken replies are silent. Turn media volume up.', SettingsTarget.sound);
    } else {
      hearing = ReadinessItem('audibility', 'Hearing Haley', ReadinessState.ready,
          'Media volume is $volume of $volumeMax. Android cannot tell her whether you heard her.');
    }

    return [assistant, permission, mic, voice, wake, background, locked, hearing, ...notVerifiable];
  }

  /// True only when Android reported the phone as locked; the panel then shows nothing else.
  static bool locked(Map<Object?, Object?>? raw) => raw?['schema'] == '1' && raw?['locked'] == 'locked';

  /// True when Android said Haley was not in front at delivery; nothing is shown until she is.
  static bool focusLost(Map<Object?, Object?>? raw) => raw?['schema'] == '1' && raw?['focus'] == 'lost';
}
