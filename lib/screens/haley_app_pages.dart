// The screens HaleyAppControl may open by name. Home sections (tasks,
// calendar, notes, new chat) are opened by the home screen itself.
import 'haley_sensors_screen.dart';
import '../services/haley_sensor_catalog.dart';
import '../services/haley_sensor_desk.dart';
import 'haley_spirit_level_screen.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../services/haley_app_control.dart';
import 'history/task_history_screen.dart';
import 'settings/haley_backup_screen.dart';
import 'settings/haley_connected_accounts_screen.dart';
import 'settings/haley_document_screen.dart';
import 'settings/haley_generated_audio_screen.dart';
import 'settings/haley_generated_images_screen.dart';
import 'settings/haley_memory_screen.dart';
import 'settings/haley_model_choices_screen.dart';
import 'settings/haley_move_screen.dart';
import 'settings/haley_text_workflow_screen.dart';
import 'settings/haley_voice_readiness_screen.dart';
import 'settings/haley_wake_settings_screen.dart';
import 'settings/jarvis_settings_screen.dart';
import 'settings/permissions_screen.dart';
import 'settings/settings_screen.dart';

/// The screen for [page], or null for the home sections.
Widget? haleyAppPage(AppPage page) => switch (page) {
      AppPage.history => const TaskHistoryScreen(),
      AppPage.settings => const SettingsScreen(),
      AppPage.jarvis => const JarvisSettingsScreen(),
      AppPage.starterFiles => const JarvisSettingsScreen(open: 'starter-files'),
      AppPage.smartHome => const HaleyConnectedAccountsScreen(at: 'service:home'),
      AppPage.skills => const JarvisSettingsScreen(open: 'workflows'),
      AppPage.permissions => const PermissionsScreen(),
      AppPage.accounts => const HaleyConnectedAccountsScreen(),
      AppPage.models => const HaleyModelChoicesScreen(),
      AppPage.wake => const HaleyWakeSettingsScreen(),
      // The old offline conversation page is merged into Home (owner, Dec 9); "Haley's voice"
      // opens the voice picker in Haley settings.
      AppPage.voice => const JarvisSettingsScreen(open: 'voice'),
      AppPage.readiness => const HaleyVoiceReadinessScreen(),
      AppPage.memory => const HaleyMemoryScreen(),
      AppPage.workflows => const HaleyTextWorkflowScreen(),
      AppPage.documents => const HaleyDocumentScreen(),
      AppPage.pictures => const HaleyGeneratedImagesScreen(),
      AppPage.audio => const HaleyGeneratedAudioScreen(),
      AppPage.move => const HaleyMoveScreen(),
      AppPage.sensors => const HaleySensorsScreen(),
      AppPage.spiritLevel => const HaleySpiritLevelScreen(),
      AppPage.compass => haleyCompassPage(),
      AppPage.sensorUses => SensorUsesScreen(desk: SensorDesk.instance),
      AppPage.lightCheck => SensorPage(SensorCatalog.of('light_lux')!, desk: SensorDesk.instance),
      AppPage.metalSweep => SensorPage(SensorCatalog.of('magnetic_ut')!, desk: SensorDesk.instance),
      AppPage.altimeter => SensorPage(SensorCatalog.of('pressure_hpa')!, desk: SensorDesk.instance),
      AppPage.chargingPower => SensorPage(SensorCatalog.of('battery_w')!, desk: SensorDesk.instance),
      AppPage.stepCounter => SensorPage(SensorCatalog.of('steps_total')!, desk: SensorDesk.instance),
      AppPage.backup => const HaleyBackupScreen(),
      AppPage.tasks || AppPage.calendar || AppPage.notes || AppPage.newChat || AppPage.conversation => null,
    };


/// Open a named Haley destination without clearing the Settings/shelf path.
/// A pending dialog belongs to the user; do not bury or dismiss it.
bool pushHaleyPage(NavigatorState navigator, AppPage page, Widget screen, {String? routeKey}) {
  Route<dynamic>? current;
  // The predicate returns true on its first visit: inspect, never pop.
  navigator.popUntil((route) {
    current = route;
    return true;
  });
  if (current is PopupRoute<dynamic>) return false;
  final name = '/haley/page/${routeKey ?? page.name}';
  if (current?.settings.name == name) return true;
  unawaited(navigator.push<void>(MaterialPageRoute<void>(
    settings: RouteSettings(name: name),
    builder: (_) => screen,
  )));
  return true;
}
