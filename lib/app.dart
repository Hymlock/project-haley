import 'dart:async';
import 'theme/haley_look.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'screens/home/home_screen.dart';
import 'screens/onboarding/onboarding_screen.dart';
import 'services/charging_telemetry_service.dart';
import 'services/haley_photo_search.dart';
import 'services/settings_service.dart';
import 'services/haley_account_route.dart';
import 'services/jarvis_service.dart';
import 'screens/settings/haley_account_notice.dart';
import 'screens/settings/haley_connected_accounts_screen.dart';
import 'screens/settings/haley_connector_sheet.dart';
import 'screens/settings/haley_model_choices_screen.dart';
import 'services/haley_pictures.dart';
import 'widgets/haley_place.dart';
import 'widgets/haley_picture_board_overlay.dart';
import 'widgets/haley_screen_help_card.dart';
import 'services/haley_media_studio_engine.dart';
import 'widgets/haley_studio_panel.dart';
import 'widgets/haley_code_panel.dart';
import 'widgets/haley_wake_image_panel.dart';
import 'widgets/haley_working_bar.dart';
import 'widgets/haley_listening_dock.dart';
import 'widgets/haley_warmup_banner.dart';
import 'theme/app_theme.dart';
import 'widgets/arc_reactor_charging_dialog.dart';

/// Root application widget with theme + onboarding routing.
class PrivateAgentApp extends StatefulWidget {
  const PrivateAgentApp({super.key});

  /// Global key for overlay dialogs and system-level screen pushes.
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  @override
  State<PrivateAgentApp> createState() => _PrivateAgentAppState();
}

class _PrivateAgentAppState extends State<PrivateAgentApp> {
  final _settings = SettingsService.instance;
  bool _chargingHudModalOpen = false;
  AppLifecycleListener? _lookLifecycle;

  @override
  void initState() {
    super.initState();
    _settings.addListener(_onSettingsChanged);
    HaleyLook.instance.addListener(_onLookChanged);
    unawaited(HaleyLook.instance.init());
    _lookLifecycle = AppLifecycleListener(onResume: () {
      unawaited(HaleyLook.instance.init());
    });
    ChargingTelemetryService.instance.showCinematicHud
        .addListener(_onChargingHudTriggered);
    // Photo search looks through new photos while the phone charges (owner switch, off by default).
    unawaited(HaleyPhotoSearch.instance.attach());
    // Asked for by voice: the same notice as the switch, and only on a screen the owner can see.
    HaleyAccountRoute.showNotice = () async {
      final context = PrivateAgentApp.navigatorKey.currentContext;
      if (context == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return false;
      return showAccountNotice(context);
    };
    HaleyAccountRoute.showConnect = (name) async {
      final context = PrivateAgentApp.navigatorKey.currentContext;
      if (context == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      await showHaleyConnectorSheet(context, name: name);
    };
    HaleyAccountRoute.showService = (row) async {
      final context = PrivateAgentApp.navigatorKey.currentContext;
      if (context == null || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
      final provider = row.startsWith('service:') ? row.substring(8) : '';
      if (row == HaleyAccountRoute.providerSetupRow || SettingsService.providers.containsKey(provider)) {
        await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => HaleyModelChoicesScreen(provider: provider)));
      } else {
        await HaleyConnectedAccountsScreen.open(context, at: row);
      }
    };
  }

  @override
  void dispose() {
    _lookLifecycle?.dispose();
    HaleyPhotoSearch.instance.detach();
    ChargingTelemetryService.instance.showCinematicHud
        .removeListener(_onChargingHudTriggered);
    HaleyAccountRoute.showNotice = null;
    HaleyAccountRoute.showConnect = null;
    HaleyAccountRoute.showService = null;
    _settings.removeListener(_onSettingsChanged);
    HaleyLook.instance.removeListener(_onLookChanged);
    super.dispose();
  }

  void _onChargingHudTriggered() {
    if (ChargingTelemetryService.instance.showCinematicHud.value &&
        !_chargingHudModalOpen) {
      ChargingTelemetryService.instance.showCinematicHud.value = false;
      final nav = PrivateAgentApp.navigatorKey.currentState;
      if (nav != null) {
        _chargingHudModalOpen = true;
        showDialog(
          context: nav.context,
          barrierColor: Colors.black.withValues(alpha: 0.7),
          builder: (_) => const ArcReactorChargingDialog(),
        ).whenComplete(() {
          _chargingHudModalOpen = false;
        });
      }
    }
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  /// A new look: every screen is rebuilt so the HUD takes the new colour at once (many of
  /// Jarvis's widgets are const and would otherwise keep the old one until reopened).
  void _onLookChanged() {
    if (!mounted) return;
    setState(() {});
    void rebuild(Element e) {
      e.markNeedsBuild();
      e.visitChildren(rebuild);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final root = WidgetsBinding.instance.rootElement;
      if (root != null) rebuild(root);
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: PrivateAgentApp.navigatorKey,
      title: 'Haley',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(seed: HaleyLook.instance.matchPhone ? HaleyLook.instance.seed : null),
      darkTheme: AppTheme.dark(seed: HaleyLook.instance.matchPhone ? HaleyLook.instance.accent : null),
      themeMode: _settings.themeMode,
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          // The clock and battery suit the page, also on pages without a bar; and every page comes
          // back where it was left.
          if (child != null)
            AnnotatedRegion<SystemUiOverlayStyle>(
              value: AppTheme.overlay(Theme.of(context).brightness),
              // A long job's strip sits at the top: the page moves down for it, its title stays readable.
              child: ValueListenableBuilder<double>(
                valueListenable: HaleyWorkingBar.room,
                child: HaleyPlace(child: child),
                builder: (context, room, page) {
                  final m = MediaQuery.of(context);
                  return MediaQuery(
                    data: m.copyWith(padding: m.padding.copyWith(top: m.padding.top + room), viewPadding: m.viewPadding.copyWith(top: m.viewPadding.top + room)),
                    child: page!,
                  );
                },
              ),
            ),
          const Positioned.fill(child: _HaleyPanels()),
          if (_settings.onboardingComplete) const Positioned(top: 0, left: 0, right: 0, child: HaleyWarmupBanner()),
        ],
      ),
      home: _settings.onboardingComplete
          ? const HaleyDark(child: HomeScreen())
          : OnboardingScreen(onFinished: () => setState(() {})),
    );
  }
}

/// Haley's panels sit above the page navigator, so they get an overlay of their own: their
/// buttons' tooltips need one, and without it the studio header broke (phone, Dec 8: the
/// red screen and "This part of the screen hit an error" in the media studio).
class _HaleyPanels extends StatefulWidget {
  const _HaleyPanels();

  @override
  State<_HaleyPanels> createState() => _HaleyPanelsState();
}

class _HaleyPanelsState extends State<_HaleyPanels> {
  late final _entry = OverlayEntry(
    builder: (_) => Stack(
      fit: StackFit.expand,
      children: [
        HaleyWakeImagePanel(tool: JarvisService.instance.wakeImages),
        HaleyDark(page: false, child: HaleyPictureBoardOverlay(board: haleyPictureBoard)),
        HaleyStudioPanel(studio: haleyStudio, player: haleyStudioPlayer),
        const HaleyCodePanel(),
        const HaleyWorkingBar(),
        const HaleyScreenHelpCard(),
        HaleyListeningDock(
          changes: JarvisService.instance,
          read: () {
            final j = JarvisService.instance;
            return (phase: j.phase, heard: j.lastUserSpeech, said: j.lastJarvisSpeech);
          },
          covered: () =>
              (PrivateAgentApp.navigatorKey.currentState?.canPop() ?? false) || haleyStudio.presentation.value != null,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}
