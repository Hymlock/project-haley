import '../../widgets/haley_loading.dart';
import 'package:flutter/material.dart';

import '../haley_nearby_screen.dart';

import '../../services/settings_service.dart';
import '../../services/permission_manager_service.dart';
import 'haley_default_assistant_card.dart';
import 'haley_code_scratchpad_button.dart';
import 'haley_otp_tile.dart';
import 'haley_connected_accounts_screen.dart';
import 'haley_owner_check_tile.dart';
import 'haley_photo_search_tile.dart';
import 'haley_sensor_record_tile.dart';
import 'haley_direct_call_tile.dart';
import 'haley_digest_tile.dart';
import 'haley_recording_notes_tile.dart';
import 'permission_setup_screen.dart';
import '../../services/haley_setting_bridge.dart';
import '../../widgets/haley_setting_routes_panel.dart';
import '../../widgets/haley_shell_status.dart';
import '../../widgets/haley_rows.dart';

/// Centralized permissions management screen for user ease:
/// Audits and requests all required permissions for Voice, SMS, Email, and Device Automation.
class PermissionsScreen extends StatefulWidget {
  const PermissionsScreen({super.key, this.service});

  final PermissionManagerService? service;

  @override
  State<PermissionsScreen> createState() => _PermissionsScreenState();
}

class _PermissionsScreenState extends State<PermissionsScreen>
    with WidgetsBindingObserver {
  late final _service = widget.service ?? PermissionManagerService.instance;
  bool _guiding = false;

  void _closeGuide() {
    setState(() => _guiding = false);
    _service.refresh();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _service.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _service.refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_guiding) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _closeGuide();
        },
        child: PermissionSetupScreen(onExitGuided: _closeGuide),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Permissions and switches'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _service.refresh(),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _service,
        builder: (context, _) {
          // Only before the first reading: the page is read again each time the owner comes back
          // from Android, and must still be where they left it.
          if (_service.isLoading && _service.permissions.isEmpty) {
            return const HaleyLoading('Checking permissions');
          }

          final granted = _service.grantedCount;
          final total = _service.totalCount;

          return ListView(
            key: const PageStorageKey('permissions'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
            children: [
              _standing(granted, total),
              const HaleyGroup(title: 'Connected accounts', rows: [HaleyConnectedAccountsTile()]),
              HaleyGroup(
                title: 'What Haley may do',
                rows: [
                  ListenableBuilder(
                    listenable: SettingsService.instance,
                    builder: (context, _) => SwitchListTile(
                      title: const Text('Online features'),
                      subtitle: const Text(
                        'Off: Haley works offline and starts no new internet requests (a smart home hub on your own network still works). '
                        'On: features you choose (online voices, web answers, connectors) may go online.',
                      ),
                      value: SettingsService.instance.onlineAllowed,
                      onChanged: (on) => SettingsService.instance.setOnlineAllowed(on),
                    ),
                  ),
                  ListenableBuilder(
                    listenable: SettingsService.instance,
                    builder: (context, _) => SwitchListTile(
                      title: const Text('Share our conversation with the online model'),
                      subtitle: const Text(
                        'On: your online chat model sees the last few turns, so "how tall can they get" follows on. '
                        'Private requests stay on the phone. Off: only each new question goes online.',
                      ),
                      value: SettingsService.instance.onlineSeesConversation == true,
                      onChanged: (on) => SettingsService.instance.setOnlineSeesConversation(on),
                    ),
                  ),
                  const HaleyDirectCallTile(),
                  const HaleyDigestTile(),
                  const HaleyOtpTile(),
                  const HaleyPhotoSearchTile(),
                  const HaleyRecordingNotesTile(),
                  ListenableBuilder(
                    listenable: SettingsService.instance,
                    builder: (context, _) => SwitchListTile(
                      title: const Text('Ringtone and alarm sounds'),
                      subtitle: const Text(
                        'On: Haley may set a sound she made as your ringtone, alarm or notification sound. '
                        'She asks before each change. Needs "Modify system settings".',
                      ),
                      value: SettingsService.instance.phoneSoundsAllowed,
                      onChanged: (on) => SettingsService.instance.setPhoneSoundsAllowed(on),
                    ),
                  ),
                  const HaleyNearbyTile(),
                  const HaleyOwnerCheckTile(),
                  const HaleySensorRecordTile(),
                ],
              ),
              // The shell's state shows here too, not only in Set up permissions (owner, Dec 10).
              HaleyGroup(
                title: 'Faster phone control',
                rows: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(HaleyGrid.edge, 4, HaleyGrid.edge, 10),
                    child: HaleyShellStatus(),
                  ),
                  // Only in a build that contains direct setting routes; otherwise nothing to switch.
                  if (HaleySettingBridge.built) ...const [
                    Padding(padding: EdgeInsets.symmetric(horizontal: HaleyGrid.edge), child: HaleyDirectRoutesSwitch()),
                    Padding(padding: EdgeInsets.symmetric(horizontal: HaleyGrid.edge), child: HaleyLearnRoutesSwitch()),
                  ],
                ],
              ),
              _permissionGroup('Calls, texts and notifications', const {
                AppPermissionType.phoneCalls,
                AppPermissionType.sms,
                AppPermissionType.notificationListener,
                AppPermissionType.contacts,
                AppPermissionType.notifications,
              }),
              _permissionGroup('Voice, screen control and files', const {
                AppPermissionType.selectedFolder,
                AppPermissionType.allFiles,
                AppPermissionType.shizuku,
                AppPermissionType.microphone,
                AppPermissionType.accessibility,
                AppPermissionType.overlay,
                AppPermissionType.batteryOptimization,
              }),
              _permissionGroup('Phone access', const {
                AppPermissionType.calendar,
                AppPermissionType.photos,
                AppPermissionType.camera,
                AppPermissionType.music,
                AppPermissionType.location,
                AppPermissionType.assistant,
                AppPermissionType.usageAccess,
                AppPermissionType.systemSettings,
                AppPermissionType.secureSettings,
                AppPermissionType.doNotDisturb,
                AppPermissionType.restricted,
              }, first: const HaleyDefaultAssistantCard()),
              // Voice, wake, voice check, pictures, sounds and documents each have their own shelf
              // entry; their buttons here were duplicates (UI audit, owner Dec 8).
              const HaleyCodeScratchpadButton(),
              OutlinedButton.icon(
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: const Text('Open Android settings for Haley'),
                onPressed: () => _service.openAppInfo(),
              ),
            ],
          );
        },
      ),
    );
  }

  /// How much is allowed, and the two ways to allow more, side by side.
  Widget _standing(int granted, int total) {
    final t = Theme.of(context);
    final done = granted == total;
    final tint = done ? Colors.green : t.colorScheme.primary;
    return HaleyGroup(
      title: 'Set up',
      rows: [
        HaleyRow(
          mark: Icons.security_rounded,
          tint: tint,
          title: '$granted of $total permissions allowed',
          detail: done ? 'Everything Haley needs is allowed. Choosing a folder is separate, and optional.' : 'Some features need your permission first.',
        ),
        Padding(
          padding: const EdgeInsets.all(HaleyGrid.edge),
          child: Column(children: [
            // The "N of M allowed" line already says it; a screen reader read the bar
            // as a bare "30" (UI audit, Dec 9).
            ExcludeSemantics(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: total == 0 ? 0 : granted / total,
                  minHeight: 6,
                  backgroundColor: t.colorScheme.onSurface.withValues(alpha: 0.1),
                  valueColor: AlwaysStoppedAnimation<Color>(tint),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: HaleyButton('Guided setup', () => setState(() => _guiding = true))),
              const SizedBox(width: HaleyGrid.gap),
              Expanded(
                child: HaleyButton('Allow the basics', () async {
                  await _service.requestAllCorePermissions();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Permissions requested'), duration: Duration(seconds: 2)),
                  );
                }),
              ),
            ]),
          ]),
        ),
      ],
    );
  }

  Widget _permissionGroup(String title, Set<AppPermissionType> types, {Widget? first}) => HaleyGroup(
        title: title,
        rows: [
          ?first,
          for (final p in _service.permissions)
            if (types.contains(p.type)) _permission(p),
        ],
      );

  Widget _permission(AppPermissionInfo p) {
    final folder = p.type == AppPermissionType.selectedFolder && p.isGranted;
    final optional = !p.isGranted && p.statusLabel == AppPermissionInfo.optionalFolder;
    final tint = p.isGranted ? Colors.green : optional ? Theme.of(context).colorScheme.primary : Colors.amber.shade900;
    final change = p.isGranted && (p.type == AppPermissionType.calendar || p.type == AppPermissionType.photos);
    Future<void> ask() => _service.requestPermission(p.type);
    return HaleyRow(
      key: PageStorageKey('permission-${p.type.name}'),
      mark: p.icon,
      tint: tint,
      title: p.title,
      state: (
        p.isGranted ? Icons.check_circle_rounded : optional ? Icons.info_outline_rounded : Icons.error_outline_rounded,
        p.statusLabel ?? (p.isGranted ? 'Allowed' : (p.isSystemSettingsOnly ? 'Not set up' : 'Not allowed yet')),
      ),
      detail: p.description,
      control: folder || (p.isGranted && !change)
          ? null
          : HaleyButton(
              change ? 'Change' : p.type == AppPermissionType.selectedFolder ? 'Choose' : p.isSystemSettingsOnly ? 'Open' : 'Allow',
              ask,
            ),
      more: !folder
          ? const []
          : [
              TextButton(onPressed: ask, child: const Text('Change folder')),
              TextButton(onPressed: _previewFolder, child: const Text('Preview folder contents')),
              TextButton(onPressed: _removeFolder, child: const Text('Remove folder access')),
            ],
    );
  }

  Future<void> _previewFolder() async {
    final names = await _service.previewSelectedFolder();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Selected folder preview'),
        content: SizedBox(width: 320, child: SingleChildScrollView(child: Text(names))),
        actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Done'))],
      ),
    );
  }

  Future<void> _removeFolder() async {
    final revoke = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove folder access?'),
        content: const Text('Haley will lose access to this folder. Your files will not be changed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove access')),
        ],
      ),
    );
    if (revoke != true || !mounted) return;
    final removed = await _service.revokeSelectedFolder();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(removed ? 'Folder access removed.' : 'Could not remove folder access. Try again.')),
    );
  }
}
