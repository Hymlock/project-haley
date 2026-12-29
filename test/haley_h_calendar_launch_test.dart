import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const launch = MethodChannel('installed_apps');
  const tts = MethodChannel('flutter_tts');
  const google = 'com.google.android.calendar';
  final attempts = <String>[];
  var present = true;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    attempts.clear();
    present = true;
    messenger.setMockMethodCallHandler(tts, (_) async => 1);
    messenger.setMockMethodCallHandler(launch, (call) async {
      if (call.method == 'startApp') {
        attempts.add((call.arguments as Map)['package_name'] as String);
        return present;
      }
      return null;
    });
    HaleyHeadlessTurn.cardUnlocked = true;
  });
  tearDown(() {
    HaleyHeadlessTurn.cardUnlocked = false;
    messenger.setMockMethodCallHandler(launch, null);
    messenger.setMockMethodCallHandler(tts, null);
  });

  test(
    'card and remembered launch keep the explicit Calendar target',
    () async {
      final card = HaleyHeadlessTurn(
        announce: (_) {},
        deviceFacts: (_, [_]) async => null,
      );
      final googleCard = await card.run('open Google Calendar');
      expect(googleCard['handled'], true);
      expect(googleCard['launch'], 'google-calendar');
      final phoneCard = await card.run('open my calendar');
      expect(phoneCard['handled'], true);
      expect(phoneCard['launch'], 'calendar-app');
      final remembered = await answerCalendarLaunch(
        'open Google Calendar',
        withoutScreen: true,
      );
      expect(remembered?.result?['launch'], 'google-calendar');
      expect(
        await answerCalendarLaunch(
          "what's on my calendar",
          withoutScreen: true,
        ),
        isNull,
      );
      expect(
        await answerCalendarLaunch(
          "open Haley's calendar",
          withoutScreen: true,
        ),
        isNull,
      );
      expect(attempts, isEmpty); // The native card presenter owns the launch.
    },
  );

  for (final origin in [
    JarvisTurnOrigin.ownerTyped,
    JarvisTurnOrigin.ownerVoice,
  ]) {
    test(
      'the explicit request never selects a substitute calendar: $origin',
      () async {
        final jarvis = JarvisService.instance;
        await jarvis
            .processCommand('open Google Calendar', origin: origin)
            .timeout(const Duration(seconds: 8));
        expect(jarvis.lastJarvisSpeech, 'Opening Google Calendar.');
        expect(attempts, [google]);
        attempts.clear();
        present = false;
        await jarvis
            .processCommand('open Google Calendar', origin: origin)
            .timeout(const Duration(seconds: 8));
        expect(
          jarvis.lastJarvisSpeech,
          contains("couldn't open Google Calendar"),
        );
        expect(attempts, [google]);
      },
    );
  }
}
