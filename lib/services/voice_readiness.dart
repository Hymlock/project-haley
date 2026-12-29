// Read-only voice readiness: what Android reports, and what it can not.
//
// The native side (HaleyVoiceReadiness.java) answers 'status' with a fixed
// vocabulary. Anything missing, malformed or unexpected is shown as "can not
// tell", never as ready. Some things can not be checked by any ordinary app;
// they are always listed as not verifiable so the panel never over-claims.
import 'package:flutter/services.dart';

enum ReadinessState { ready, needsAction, unknown, unsupported, notVerifiable }

/// A standard Settings screen the owner may open by tapping; never opened automatically.
enum SettingsTarget { assistant, appDetails }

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

  /// What no ordinary Android app can confirm, listed every time.
  static const notVerifiable = [
    ReadinessItem('audibility', 'Hearing Haley', ReadinessState.notVerifiable,
        'Haley can tell when a reply finished playing at a volume above zero, not whether you heard it.'),
    ReadinessItem('alwaysOn', 'Always-on wake', ReadinessState.notVerifiable,
        'Listening for the wake phrase with the screen off is not available or tested yet.'),
    ReadinessItem('lockedWake', 'Wake while locked', ReadinessState.notVerifiable,
        'Waking Haley on the lock screen is not available or tested yet.'),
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

    return [assistant, permission, mic, voice, wake, ...notVerifiable];
  }

  /// True only when Android reported the phone as locked; the panel then shows nothing else.
  static bool locked(Map<Object?, Object?>? raw) => raw?['schema'] == '1' && raw?['locked'] == 'locked';

  /// True when Android said Haley was not in front at delivery; nothing is shown until she is.
  static bool focusLost(Map<Object?, Object?>? raw) => raw?['schema'] == '1' && raw?['focus'] == 'lost';
}
