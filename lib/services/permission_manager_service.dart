import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../screens/settings/permission_setup_screen.dart' show permissionSetupCount;
import 'haley_bubble.dart';
import 'haley_account_keys.dart';
import 'inbox_service.dart';
import 'haley_files_access.dart';
import 'screen_automation_service.dart';

enum AppPermissionType {
  microphone,
  sms,
  contacts,
  notifications,
  accessibility,
  overlay,
  notificationListener,
  batteryOptimization,
  shizuku,
  selectedFolder,
  allFiles,
  camera,
  location,
  usageAccess,
  systemSettings,
  secureSettings,
  assistant,
  doNotDisturb,
  restricted,
  // Shown in setup but missing here until the UI audit (Dec 9).
  phoneCalls,
  music,
  calendar,
  photos,
}

class AppPermissionInfo {
  static const optionalFolder = 'Not chosen, optional';
  final AppPermissionType type;
  final String title;
  final String description;
  final IconData icon;
  final bool isGranted;
  final bool isSystemSettingsOnly;
  final String? statusLabel;

  const AppPermissionInfo({
    required this.type,
    required this.title,
    required this.description,
    required this.icon,
    required this.isGranted,
    this.isSystemSettingsOnly = false,
    this.statusLabel,
  });
}

/// Centralized permissions manager that audits and requests all Android permissions
/// for hands-free voice, SMS inbox, email triage, and device automation.
class PermissionManagerService extends ChangeNotifier {
  PermissionManagerService._();
  static final PermissionManagerService instance = PermissionManagerService._();
  static const _folder = MethodChannel('com.local.haley/folder_access');
  // The same native check the permission walkthrough uses (HaleyPermissionSetup.state), so the
  // panel and the walkthrough always agree with Android (owner, Dec 8: "look at state checks").
  static const _setup = MethodChannel('com.local.haley/permission_setup');

  Future<Map<String, Object?>> _nativeState() async {
    try {
      return await _setup.invokeMapMethod<String, Object?>('state') ?? const {};
    } on PlatformException {
      return const {};
    } on MissingPluginException {
      return const {};
    }
  }

  Future<void> _openSetupPage(String key) async {
    try {
      await _setup.invokeMethod<String>('open', key);
    } on PlatformException {
      await openAppSettings();
    } on MissingPluginException {
      await openAppSettings();
    }
  }

  Future<bool> _folderState(String method) async {
    try {
      return await _folder.invokeMethod<bool>(method) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  List<AppPermissionInfo> _permissions = [];
  bool _isLoading = false;

  List<AppPermissionInfo> get permissions => List.unmodifiable(_permissions);
  bool get isLoading => _isLoading;

  /// The guided page's own count, so the two pages always agree.
  ({int on, int all}) _count = (on: 0, all: 0);
  int get grantedCount => _count.all > 0 ? _count.on : _permissions.where((p) => p.isGranted).length;
  int get totalCount => _count.all > 0 ? _count.all : _permissions.length;

  Future<void> refresh() async {
    _isLoading = true;
    notifyListeners();

    final native = await _nativeState();
    bool? said(String key) => native[key] is bool ? native[key] as bool : null;
    final micStatus = await Permission.microphone.isGranted;
    final smsStatus = await Permission.sms.isGranted;
    final contactsStatus = await Permission.contacts.isGranted;
    final notifStatus = await Permission.notification.isGranted;
    final batteryStatus = said('battery') ?? await Permission.ignoreBatteryOptimizations.isGranted;

    final screen = ScreenAutomationService.instance;
    final accessibilityPackaged = await screen.isAccessibilityPackaged();
    final accessibilityStatus =
        accessibilityPackaged && (said('accessibility') ?? await screen.isServiceEnabled());
    final overlayStatus = said('overlay') ?? await HaleyBubble.instance.allowed();
    final notifListenerStatus = said('notificationAccess') ??
        await InboxService.instance.isNotificationListenerEnabled();

    final folderStatus = await _folderState('hasReadAccess');
    final allFilesStatus = said('allFiles') ?? await Permission.manageExternalStorage.isGranted;
    final shizuku=await HaleyFilesAccess.status();
    _count = permissionSetupCount({...native, 'shizuku': shizuku.allowed});
    _permissions = [
      // Shizuku's row only when Shizuku is on the phone (owner, Dec 8); support stays in full.
      if (said('shizukuInstalled') != false) AppPermissionInfo(type:AppPermissionType.shizuku,title:'Shizuku access',description:HaleyFilesAccess.describe(shizuku),icon:Icons.folder_special,isGranted:shizuku.allowed,isSystemSettingsOnly:true),
      AppPermissionInfo(
        type: AppPermissionType.selectedFolder,
        title: 'Selected Phone Folder',
        description:
            folderStatus
                ? 'A folder is chosen. Haley can reach it and what is in it.'
                : allFilesStatus
                    ? 'No folder chosen. Haley needs one to open and save documents.'
                    : 'No folder chosen. Only the folder you choose in Android and its contents are accessible.',
        icon: Icons.folder_open_rounded,
        isGranted: folderStatus,
        // Documents open and save only through a chosen folder, All Files Access or not (Dec 29).
        statusLabel: folderStatus ? 'Chosen' : 'Not chosen',
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.allFiles,
        title: 'All Files Access',
        description:
            'Lets Haley find, open and manage files anywhere on the phone, like a full file manager. Android/data and obb also need Shizuku.',
        icon: Icons.snippet_folder_rounded,
        isGranted: allFilesStatus,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.phoneCalls,
        title: 'Phone calls',
        description: 'So Haley can tell you who is calling, answer when you say so, and start calls you ask for.',
        icon: Icons.call_outlined,
        isGranted: await Permission.phone.isGranted,
      ),
      AppPermissionInfo(
        type: AppPermissionType.music,
        title: 'Music and videos',
        description: 'So Haley can find and play the songs and videos on your phone.',
        icon: Icons.library_music_outlined,
        isGranted: await Permission.audio.isGranted || await Permission.storage.isGranted,
      ),
      AppPermissionInfo(
        type: AppPermissionType.calendar,
        title: 'Calendar',
        description: 'Read your calendar, and add, move or remove events when you ask.',
        icon: Icons.calendar_today_outlined,
        isGranted: said('calendar') == true,
        statusLabel: switch (said('calendar')) {
          true => 'Allowed', false => 'Off', null => 'Unknown',
        },
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.photos,
        title: 'Photos',
        description: 'Android access to your photo library. Separate from the Photo Search switch and All Files Access.',
        icon: Icons.photo_library_outlined,
        isGranted: said('photos') == true,
        statusLabel: switch (native['photosScope']) {
          'full' => 'All photos', 'selected' => 'Selected photos', 'off' => 'Off',
          _ => 'Unknown',
        },
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.camera,
        title: 'Camera',
        description: 'So Haley can look at things when you ask.',
        icon: Icons.photo_camera_outlined,
        isGranted: said('camera') ?? await Permission.camera.isGranted,
      ),
      AppPermissionInfo(
        type: AppPermissionType.location,
        title: 'Precise Location',
        description: 'So "nearest" means nearest to you. Used only when you ask.',
        icon: Icons.my_location_rounded,
        isGranted: said('location') ?? await Permission.location.isGranted,
      ),
      AppPermissionInfo(
        type: AppPermissionType.assistant,
        title: 'Default Assistant',
        description: 'So the wake phrase answers over any app and on the lock screen.',
        icon: Icons.assistant_rounded,
        isGranted: said('assistant') ?? false,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.usageAccess,
        title: 'Usage Access',
        description: 'So Haley knows which app is in front.',
        icon: Icons.query_stats_rounded,
        isGranted: said('usageAccess') ?? false,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.systemSettings,
        title: 'Change System Settings',
        description: 'So Haley can change brightness and screen timeout.',
        icon: Icons.brightness_6_rounded,
        isGranted: said('systemSettings') ?? false,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.secureSettings,
        title: 'Secure Settings (one tap)',
        description: 'Lets the one-tap Shizuku start switch Wireless debugging on by itself after a restart (on Wi-Fi). '
            'Granted once with the phone plugged into the PC: adb shell pm grant ${HaleyAccountKeys.package} android.permission.WRITE_SECURE_SETTINGS',
        icon: Icons.admin_panel_settings_rounded,
        isGranted: said('secureSettings') ?? false,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.doNotDisturb,
        title: 'Do Not Disturb Access',
        description: 'So "silence my phone" and "turn on Do Not Disturb" work by voice.',
        icon: Icons.do_not_disturb_on_outlined,
        isGranted: said('doNotDisturb') ?? false,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.restricted,
        title: 'Sideload Lock Lifted',
        description: 'Android locks screen control and notification access for apps installed from a file until this is lifted.',
        icon: Icons.lock_open_rounded,
        isGranted: said('restricted') ?? false,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.microphone,
        title: 'Microphone & Voice Input',
        description:
            'Enables "Haley" wake word detection and hands-free desk mode listening.',
        icon: Icons.mic_rounded,
        isGranted: micStatus,
      ),
      AppPermissionInfo(
        type: AppPermissionType.sms,
        title: 'SMS Inbox & Messaging',
        description:
            'Allows reading incoming SMS messages, verification codes, and drafting text replies.',
        icon: Icons.sms_outlined,
        isGranted: smsStatus,
      ),
      AppPermissionInfo(
        type: AppPermissionType.contacts,
        title: 'Contacts Access',
        description:
            'Resolves names for voice commands like "Text John" or "Call Mom".',
        icon: Icons.contacts_outlined,
        isGranted: contactsStatus,
      ),
      AppPermissionInfo(
        type: AppPermissionType.notificationListener,
        title: 'Email & Notification Access',
        description:
            'Enables live incoming email triage and notification summaries for Gmail & Outlook.',
        icon: Icons.mark_email_unread_outlined,
        isGranted: notifListenerStatus,
        isSystemSettingsOnly: true,
      ),
      if (accessibilityPackaged) AppPermissionInfo(
        type: AppPermissionType.accessibility,
        title: 'Accessibility Service',
        description:
            'Lets Haley use the bundled screen-control service after you enable it in Android.',
        icon: Icons.accessibility_new_rounded,
        isGranted: accessibilityStatus,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.overlay,
        title: 'Display Over Other Apps',
        description:
            'Shows the floating Haley bubble over your other apps.',
        icon: Icons.layers_outlined,
        isGranted: overlayStatus,
        isSystemSettingsOnly: true,
      ),
      AppPermissionInfo(
        type: AppPermissionType.notifications,
        title: 'System Notifications',
        description:
            'Sends calendar alerts, daily morning briefings, and background status updates.',
        icon: Icons.notifications_active_outlined,
        isGranted: notifStatus,
      ),
      AppPermissionInfo(
        type: AppPermissionType.batteryOptimization,
        title: 'Unrestricted Background Battery',
        description:
            'Prevents Android OS from sleeping or terminating continuous listening in desk mode.',
        icon: Icons.battery_charging_full_rounded,
        isGranted: batteryStatus,
        isSystemSettingsOnly: true,
      ),
    ];

    _isLoading = false;
    notifyListeners();
  }

  Future<bool> revokeSelectedFolder() async {
    final removed = await _folderState('revokeSelectedFolder');
    await refresh();
    return removed;
  }

  Future<String> previewSelectedFolder() async {
    try {
      final page = await _folder.invokeMapMethod<String, Object?>(
        'listSelectedFolder',
      );
      final raw = page?['items'];
      if (raw is! List) return 'Could not read the selected folder.';
      final names = <String>[];
      for (final item in raw) {
        if (item is! Map || item['name'] is! String) continue;
        final name = (item['name'] as String)
            .replaceAll(
              RegExp(r'[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'),
              ' ',
            )
            .trim();
        if (name.isEmpty) continue;
        names.add(item['directory'] == true ? '$name (folder)' : name);
      }
      if (names.isEmpty) return 'No items were found in the selected folder.';
      return [
        ...names,
        if (page?['more'] == true) 'More items are in the folder.',
      ].join('\n');
    } on PlatformException catch (error) {
      return error.message ?? 'Could not read the selected folder.';
    } on MissingPluginException {
      return 'The folder preview is not available in this build.';
    }
  }

  /// Requests or navigates to the setting for a specific permission.
  Future<bool> requestPermission(AppPermissionType type) async {
    switch (type) {
      case AppPermissionType.calendar:
      case AppPermissionType.photos:
        await _openSetupPage(type.name);
        return false; // Opening settings is not the same as granting access.
      case AppPermissionType.shizuku:
        final ok=await HaleyFilesAccess.request(); await refresh(); return ok;
      case AppPermissionType.selectedFolder:
        final allowed = await _folderState('chooseFolder');
        await refresh();
        return allowed;
      case AppPermissionType.microphone:
        final status = await Permission.microphone.request();
        await refresh();
        return status.isGranted;

      case AppPermissionType.sms:
        final status = await Permission.sms.request();
        await refresh();
        return status.isGranted;

      case AppPermissionType.contacts:
        final status = await Permission.contacts.request();
        await refresh();
        return status.isGranted;

      case AppPermissionType.notifications:
        final status = await Permission.notification.request();
        await refresh();
        return status.isGranted;

      case AppPermissionType.accessibility:
        final screen = ScreenAutomationService.instance;
        if (!await screen.isAccessibilityPackaged()) return false;
        await screen.openAccessibilitySettings();
        return false;

      case AppPermissionType.overlay:
        await InboxService.instance.openOverlaySettings();
        return false;

      case AppPermissionType.notificationListener:
        await InboxService.instance.openNotificationListenerSettings();
        return false;

      case AppPermissionType.batteryOptimization:
        await InboxService.instance.openBatteryOptimizationSettings();
        return false;

      case AppPermissionType.phoneCalls:
        final phone = await Permission.phone.request();
        await refresh();
        return phone.isGranted;

      case AppPermissionType.music:
        final media = await [Permission.audio, Permission.videos, Permission.storage].request();
        await refresh();
        return media.values.any((s) => s.isGranted);

      case AppPermissionType.camera:
        final cam = await Permission.camera.request();
        await refresh();
        return cam.isGranted;

      case AppPermissionType.location:
        final loc = await Permission.location.request();
        await refresh();
        return loc.isGranted;

      case AppPermissionType.assistant:
      case AppPermissionType.usageAccess:
      case AppPermissionType.systemSettings:
      case AppPermissionType.secureSettings:
      case AppPermissionType.doNotDisturb:
      case AppPermissionType.restricted:
        await _openSetupPage(type.name);
        return false;

      case AppPermissionType.allFiles:
        // Android's own "All files access" page for Haley; the owner flips the switch.
        final status = await Permission.manageExternalStorage.request();
        await refresh();
        return status.isGranted;
    }
  }

  /// Requests all standard runtime dialog permissions in one batch.
  Future<void> requestAllCorePermissions() async {
    await [
      Permission.microphone,
      Permission.sms,
      Permission.contacts,
      Permission.notification,
    ].request();
    await refresh();
  }

  /// Opens the Android App Info page where all permissions can be managed.
  Future<void> openAppInfo() async {
    await openAppSettings();
  }
}
