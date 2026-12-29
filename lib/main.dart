import 'widgets/haley_card_host.dart';
import 'services/haley_studio_bridge.dart';
import 'services/voice_service.dart';
import 'services/haley_circle.dart';
import 'services/haley_switch_watch.dart';
import 'services/haley_live_camera.dart' show haleyCardCamera, haleyLiveCamera;
import 'services/haley_filing.dart';
import 'services/haley_sensor_desk.dart';
import 'services/haley_bubble.dart';
import 'services/haley_ask.dart';
import 'services/haley_media_studio_engine.dart';
import 'dart:async';
import 'services/haley_pc_link.dart';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'services/calendar_reminder_service.dart';
import 'services/haley_headless_turn.dart';
import 'services/haley_online_gate.dart';
import 'services/haley_screen_diagnostic.dart';
import 'services/haley_voice_runtime.dart';
import 'services/hermes_evolution_service.dart';
import 'services/jarvis_service.dart';
import 'services/native_bridge_service.dart';
import 'services/haley_service_setup.dart';
import 'services/settings_service.dart';
import 'services/haley_timers.dart';
import 'services/haley_undo_doors.dart';
import 'services/task_executor.dart';
import 'services/haley_telegram_desk.dart';
import 'services/todo_service.dart';

Future<void> main() async {
  // Opt-in startup stages only. Never print settings, input, or profiles.
  const traceEnabled = bool.fromEnvironment('HALEY_STARTUP_TIMING');
  final startup = traceEnabled ? (Stopwatch()..start()) : null;
  void mark(String stage) {
    if (startup != null) {
      debugPrint('HaleyStartup $stage elapsedUs=${startup.elapsedMicroseconds}');
    }
  }

  HaleyBinding.ensure();
  _logScreenErrors();
  NativeBridgeService.instance.init();
  initHaleyStudio();
  // Her screen's recorder and player answer the wake card's engine (Dec 29).
  if (Platform.isAndroid) HaleyStudioBridge.serve(haleyStudio, haleyStudioPlayer);
  mark('bridgeInitialized');

  final settings = SettingsService.instance;
  await settings.init();
  unawaited(HaleyServiceSetup.instance.finishModel());
  await settings.settleKeys();
  HttpOverrides.global = HaleyOnlineGate();
  mark('settingsInitialized');

  final executor = TaskExecutor.instance;
  await executor.init();
  mark('executorInitialized');

  await HermesEvolutionService.instance.init();
  mark('hermesInitialized');
  await HaleyVoiceRuntime.instance.start();
  mark('haleyVoiceRuntime');
  unawaited(CalendarReminderService.instance.load());
  mark('calendarInitialized');
  await TodoService.instance.init();
  mark('todoInitialized');

  wireTelegram();
  HaleyFiling.instance.serve();
  unawaited(SensorDesk.instance.load()); // saved charts, so one can be opened by its name
  HaleyBubble.instance.onStop(() => executor.isBusy
      ? executor.cancel()
      : unawaited(JarvisService.instance.processCommand('stop', surface: AskSurface.bubble, source: AskSource.ownerTap)));
  mark('beforeRunApp');

  runApp(const PrivateAgentApp());
  HaleyPcLink.instance.start();
  // Haley's running timers: countdowns shown again and rings rescheduled after a restart or update.
  unawaited(HaleyTimers.instance.restore().catchError((Object _) => 0));
  if (traceEnabled) {
    unawaited(WidgetsBinding.instance.waitUntilFirstFrameRasterized.then(
      (_) => mark('firstFlutterFrameRasterized'),
    ));
  }
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    await JarvisService.instance.attachWakeTransport();
    mark('wakeTransportAttached');
    if (settings.jarvisAlwaysOn) JarvisService.instance.ensureAlwaysOnRunning();
    HaleySwitchWatch.instance.follow();
    wireForegroundCircleSpeech();
    haleyLiveCamera.say = (said) => unawaited(VoiceService.instance.speak(said));
  });
}

void wireForegroundCircleSpeech() {
  // Tapped answers can contain an exact crop or a private local document title.
  haleyCircle.say = (said) => unawaited(
      VoiceService.instance.speak(said, privateAccount: true));
}

/// Entry point for Haley's tools without her screen (a second engine with no window,
/// started by HaleyHeadless.java). Must stay top-level with vm:entry-point.
@pragma('vm:entry-point')
void headlessMain() {
  HaleyBinding.ensure();
  // The same online switch as Haley's screen: no socket opens from here while it is off.
  HttpOverrides.global = HaleyOnlineGate();
  HaleyHeadlessTurn.serve();
  haleyCardCircle();
  HaleySwitchWatch.instance.follow();
  haleyCardCamera(); // its buttons are answered from here when the card opened it
  unawaited(SensorDesk.instance.load());
  unawaited(SettingsService.instance.init().then((_) {
    wireTelegram(card: true); // answered from here while her screen is closed
    HaleyFiling.instance.serve();
    return HaleyServiceSetup.instance.finishModel();
  }, onError: (Object _) {}));
  // The same card layer as inside Haley, drawn over other apps by the wake panel.
  HaleyCardHost.serve();
}

/// A screen error goes into Haley's diagnostics log (what broke, and where), and the broken
/// part shows a plain note instead of the red error screen (owner, Dec 8: a red screen with
/// nothing left to tell which request did it).
void _logScreenErrors() {
  void note(String line) => unawaited(const MethodChannel('haley/hearing')
      .invokeMethod<void>('note', line.length > 900 ? line.substring(0, 900) : line)
      .catchError((Object _) {}));
  FlutterError.onError = (details) {
    if (kDebugMode) FlutterError.presentError(details);
    note(haleyScreenDiagnostic(details));
  };
  ErrorWidget.builder = (details) => const Material(
        color: Color(0x00000000),
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Text('Error (logged)',
                textAlign: TextAlign.center, style: TextStyle(color: Color(0xFFB0B0B0), fontSize: 13)),
          ),
        ),
      );
}
