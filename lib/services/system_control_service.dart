import 'dart:io' show Platform;

import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/services.dart';
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart' show Permission, PermissionCheckShortcuts;
import 'package:screen_brightness/screen_brightness.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shizuku_api/shizuku_api.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:volume_controller/volume_controller.dart';

/// Lightweight contact projection for search results.
class ContactHit {
  final String id;
  final String name;
  final String? phone;
  const ContactHit({required this.id, required this.name, this.phone});
}

/// Device-level controls: volume, brightness, alarms, contacts, dialer,
/// local notifications, and optional Shizuku shell commands.
class SystemControlService {
  SystemControlService._();
  static final SystemControlService instance = SystemControlService._();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _notificationsReady = false;
  final ShizukuApi _shizuku = ShizukuApi();

  // ------------------------------------------------------------------
  // Volume
  // ------------------------------------------------------------------

  Future<double?> getVolume() async {
    try {
      final value = await VolumeController.instance.getVolume();
      return value.isFinite && value >= 0 && value <= 1 ? value : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> setVolume(double value) async {
    try {
      await VolumeController.instance.setVolume(value.clamp(0.0, 1.0));
    } catch (_) {}
  }

  /// Strict variant for assistant confirmations: a failed plugin must not look done.
  Future<void> setCheckedMediaVolume(double value) async {
    final target = value.clamp(0.0, 1.0).toDouble();
    try {
      await VolumeController.instance.setVolume(target);
      final observed = await VolumeController.instance.getVolume();
      if ((observed - target).abs() <= 0.01) return;
    } catch (_) {
      // No reliable receipt.
    }
    throw StateError('I could not confirm that Android set the requested media volume.');
  }


  Future<void> volumeUp() async {
    final volume = await getVolume();
    if (volume != null) await setVolume(volume + 0.15);
  }

  Future<void> volumeDown() async {
    final volume = await getVolume();
    if (volume != null) await setVolume(volume - 0.15);
  }

  Future<void> setMuted(bool muted) async {
    try {
      await VolumeController.instance.setMute(muted);
    } catch (_) {}
  }

  // ------------------------------------------------------------------
  // Brightness
  // ------------------------------------------------------------------

  /// Sets system brightness (requires WRITE_SETTINGS). Falls back to
  /// app-only brightness when the permission is missing.
  Future<bool> setBrightness(double value) async {
    final v = value.clamp(0.0, 1.0);
    try {
      if (await ScreenBrightness.instance.canChangeSystemBrightness) {
        await ScreenBrightness.instance.setSystemScreenBrightness(v);
        return true;
      }
      await ScreenBrightness.instance.setApplicationScreenBrightness(v);
      return true;
    } catch (_) {
      try {
        await ScreenBrightness.instance.setApplicationScreenBrightness(v);
        return true;
      } catch (_) {
        return false;
      }
    }
  }

  /// A device-level request must not silently change only Haley's own window.
  Future<bool> setCheckedSystemBrightness(double value) async {
    final target = value.clamp(0.0, 1.0).toDouble();
    try {
      if (!await ScreenBrightness.instance.canChangeSystemBrightness) return false;
      await ScreenBrightness.instance.setSystemScreenBrightness(target);
      final observed = await ScreenBrightness.instance.system;
      if ((observed - target).abs() <= 1 / 255) return true;
    } catch (_) {
      // No reliable receipt.
    }
    throw StateError('I could not confirm that Android set the requested screen brightness.');
  }

  Future<double?> getBrightness() async {
    try {
      return await ScreenBrightness.instance.system;
    } catch (_) {
      try {
        return await ScreenBrightness.instance.application;
      } catch (_) {
        return null;
      }
    }
  }

  // ------------------------------------------------------------------
  // Alarms
  // ------------------------------------------------------------------

  Future<bool> setAlarm({
    required int hour,
    required int minute,
    String label = 'PrivateAgent alarm',
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      final intent = AndroidIntent(
        action: 'android.intent.action.SET_ALARM',
        arguments: {
          'android.intent.extra.alarm.HOUR': hour,
          'android.intent.extra.alarm.MINUTES': minute,
          'android.intent.extra.alarm.MESSAGE': label,
        },
      );
      await intent.launch();
      return true;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------
  // Contacts & dialer
  // ------------------------------------------------------------------

  Future<bool> requestContactsPermission() async {
    try {
      final status =
          await FlutterContacts.permissions.request(PermissionType.read);
      return status == PermissionStatus.granted;
    } catch (_) {
      return false;
    }
  }

  /// Fuzzy name search; returns up to [limit] hits with first phone number.
  Future<List<ContactHit>> searchContacts(String query,
      {int limit = 10}) async {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    if (!await requestContactsPermission()) return const [];
    try {
      final contacts = await FlutterContacts.getAll(
        properties: {ContactProperty.phone},
      );
      final hits = <ContactHit>[];
      for (final c in contacts) {
        final name = c.displayName ?? '';
        if (name.toLowerCase().contains(q)) {
          hits.add(ContactHit(
            id: c.id ?? '',
            name: name,
            phone: c.phones.isEmpty ? null : c.phones.first.number,
          ));
          if (hits.length >= limit) break;
        }
      }
      return hits;
    } catch (_) {
      return const [];
    }
  }

  /// Contact names that sound or spell nearly like [query], to name back to the owner
  /// ("Did you mean …?"). Never used to call or text anyone by itself.
  /// Every contact's name, for "Did you mean …?" when a spoken name finds no one.
  Future<List<String>> contactNames() async {
    if (!await requestContactsPermission()) return const [];
    try {
      final contacts = await FlutterContacts.getAll(properties: const {});
      return [for (final c in contacts) if ((c.displayName ?? '').trim().isNotEmpty) c.displayName!];
    } catch (_) {
      return const [];
    }
  }

  /// Sends one text the owner dictated and confirmed. False when Android refused or the
  /// SMS grant is missing (the caller then opens the message for the owner to send).
  /// 'sent' when Android reported it sent, 'pending' when it was handed over and nothing was
  /// heard yet (a later failure comes as a notification to the owner), else 'failed'.
  /// 'partial' when only some parts of a long text went. [attempt] is the read-back the owner said
  /// yes to: the phone takes each one once.
  Future<String> sendSms(String to, String body, {String who = '', required String attempt}) async {
    try {
      return await const MethodChannel('com.privateagent/accessibility')
              .invokeMethod<String>('sendSms', {'to': to, 'body': body, 'who': who, 'attempt': attempt}) ??
          'failed';
    } catch (_) {
      return 'failed';
    }
  }

  /// Owner switch in Permissions: "Place calls directly" (off = the dialer opens with the number).
  static const directCallsKey = 'haley_call_direct';

  Future<bool> directCallsOn() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      return prefs.getBool(directCallsKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// [direct] false keeps to the dialer even with the owner's switch on (the name was not certain).
  Future<bool> dial(String phoneNumber, {bool direct = true}) async {
    final uri = Uri(scheme: 'tel', path: phoneNumber);
    // Direct call only with the owner's switch on and Android's phone permission granted.
    if (direct && Platform.isAndroid && await directCallsOn()) {
      try {
        if (await Permission.phone.isGranted) {
          await AndroidIntent(action: 'android.intent.action.CALL', data: uri.toString()).launch();
          return true;
        }
      } catch (_) {
        // Fall back to the dialer below.
      }
    }
    try {
      return await launchUrl(uri);
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------
  // Local notifications
  // ------------------------------------------------------------------

  Future<void> _ensureNotifications() async {
    if (_notificationsReady) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('ic_haley'),
    );
    await _notifications.initialize(settings: settings);
    _notificationsReady = true;
  }

  Future<void> notify(String title, String body) async {
    try {
      await _ensureNotifications();
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          'agent_status',
          'Agent Status',
          channelDescription: 'Task progress and completion notifications',
          importance: Importance.high,
          priority: Priority.high,
        ),
      );
      await _notifications.show(
        id: DateTime.now().millisecondsSinceEpoch.remainder(1 << 31),
        title: title,
        body: body,
        notificationDetails: details,
      );
    } catch (_) {}
  }

  // ------------------------------------------------------------------
  // Shizuku (optional privileged shell)
  // ------------------------------------------------------------------

  /// Runs an ADB-shell-level command through Shizuku when it is installed,
  /// running and has granted permission. Returns null when unavailable.
  /// Shizuku is running and Haley already holds its grant: a command would really be run.
  /// Never asks for the grant.
  Future<bool> shizukuReady() async {
    try {
      return (await _shizuku.pingBinder() ?? false) && (await _shizuku.checkPermission() ?? false);
    } catch (_) {
      return false;
    }
  }

  Future<String?> runShizukuCommand(String command, {bool ask = true}) async {
    try {
      final running = await _shizuku.pingBinder() ?? false;
      if (!running) return null;
      var granted = await _shizuku.checkPermission() ?? false;
      if (!granted && ask) {
        granted = await _shizuku.requestPermission() ?? false;
      }
      if (!granted) return null;
      return await _shizuku.runCommand(command);
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------------
  // Media & Screen Automation Controls
  // ------------------------------------------------------------------

  Future<bool> takeScreenshot() async {
    try {
      final res = await const MethodChannel('com.privateagent/accessibility')
          .invokeMethod<bool>('takeScreenshot');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }
}
