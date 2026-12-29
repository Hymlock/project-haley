// Set a sound Haley generated as the phone's ringtone, alarm or notification
// sound. Behind the owner switch "Ringtone and alarm sounds" (off by default),
// Android's "Modify system settings" grant, and a fresh on-screen yes for
// every change. Uses the existing generated_audio bridge (prepareSound,
// confirmSound), the same review-token pattern as "Save copy".
import 'package:flutter/services.dart';

import 'settings_service.dart';

enum PhoneSound { ringtone, alarm, notification }

typedef SoundChannelCall = Future<Object?> Function(String method, [Object? args]);

class HaleyPhoneSounds {
  // The picker and the review screen must see the same catalog window.
  static const reviewWindow = {'limit': 100};
  HaleyPhoneSounds({SoundChannelCall? call, bool Function()? allowed})
      : _call = call ?? const MethodChannel('com.local.haley/generated_audio').invokeMethod<Object?>,
        _allowed = allowed ?? (() => SettingsService.instance.phoneSoundsAllowed);

  final SoundChannelCall _call;
  final bool Function() _allowed;

  /// Wake-card handoff only: an exact catalog version is required. This
  /// chooses the review label, never authorizes changing a sound.
  static PhoneSound? reviewKind(Object? action, Object? version) {
    if (version is! String || version.trim().isEmpty) return null;
    return switch (action) {
      'review-ringtone' => PhoneSound.ringtone,
      'review-alarm' => PhoneSound.alarm,
      'review-notification' => PhoneSound.notification,
      _ => null,
    };
  }

  static String label(PhoneSound s) => switch (s) {
        PhoneSound.ringtone => 'ringtone',
        PhoneSound.alarm => 'alarm sound',
        PhoneSound.notification => 'notification sound',
      };

  Future<Map<Object?, Object?>?> _map(String method, [Object? args]) async {
    try {
      final v = await _call(method, args);
      return v is Map ? v : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Runs the whole change; [confirm] shows the owner the exact change and returns their answer.
  /// Returns what to show or say.
  Future<String> setAs(
    Map<Object?, Object?> item,
    PhoneSound sound,
    Future<bool> Function(String name, String what) confirm,
  ) async {
    if (!_allowed()) {
      return 'Ringtone and alarm sounds are off. Turn them on in Permissions to let Haley change them.';
    }
    final review = await _map('prepareSound', {
      'id': item['id'],
      'version': item['version'],
      'type': sound.name,
      'name': item['label'] is String ? item['label'] : 'Haley sound',
    });
    final status = review?['status'];
    if (status == 'NEEDS_WRITE_SETTINGS') {
      return 'Android needs "Modify system settings" for Haley first. Its page is open: switch Haley on, then try again.';
    }
    final token = review?['token'];
    if (status != 'REVIEW' || token is! String) {
      return status == 'STALE_SOURCE'
          ? 'That sound is no longer available.'
          : 'Unlock the phone to change phone sounds.';
    }
    final name = '${review?['name'] ?? 'this sound'}';
    if (!await confirm(name, label(sound)) || !_allowed()) {
      await _map('cancelSound');
      return 'Nothing changed.';
    }
    final done = await _map('confirmSound', token);
    return switch (done?['status']) {
      'OK' => '$name is now your ${label(sound)}.',
      'NEEDS_WRITE_SETTINGS' => 'Android took back "Modify system settings", so nothing changed.',
      'UNSUPPORTED' => 'This Android version is too old for Haley to set phone sounds.',
      'EXPIRED' => 'That took too long, so nothing changed. Try again.',
      _ => 'Android did not confirm the change, so your ${label(sound)} may not have changed.',
    };
  }
}
