import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const native = MethodChannel('com.privateagent/accessibility');
  const tts = MethodChannel('flutter_tts');
  const chat = MethodChannel('com.local.haley/embedded_chat');
  late List<String> calls;
  late bool allowed;
  late bool? opened;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    allowed = true;
    opened = true;
    messenger.setMockMethodCallHandler(tts, (_) async => 1);
    messenger.setMockMethodCallHandler(chat, (_) async => null);
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'getSystemDiagnostics':
          calls.add(call.method);
          return {'manufacturer': 'FixtureLabs', 'model': 'Display Test'};
        case 'getInstalledApps':
          calls.add(call.method);
          expect(call.arguments, {'limit': 10});
          return [
            {'name': 'Fixture editor'},
          ];
        case 'hasUsageStatsPermission':
          calls.add(call.method);
          return allowed;
        case 'getAppUsageStats':
          calls.add(call.method);
          return [
            {'name': 'Fixture app', 'formatted': 'three minutes'},
          ];
        case 'openUsageStatsSettings':
          calls.add(call.method);
          return opened;
        case 'getBatteryStatus':
          calls.add(call.method);
          return {'level': 49, 'isCharging': false};
        case 'isServiceEnabled':
          return false;
      }
      return null;
    });
  });

  tearDown(() {
    for (final channel in [native, tts, chat]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test('report priority and scope preserve the old two stages', () {
    expect(
      ForegroundReport.beforeApps('phone specs and list my apps'),
      ForegroundReport.hardware,
    );
    expect(
      ForegroundReport.beforeApps('list my apps and screen time'),
      ForegroundReport.installed,
    );
    expect(ForegroundReport.beforeApps('system status'), isNull);
    expect(
      ForegroundReport.afterWorkflows('system status'),
      ForegroundReport.status,
    );
    expect(
      ForegroundReport.afterWorkflows('what is the status of that'),
      isNull,
    );
    final onCard = firstSliceAnswerers(withoutScreen: true);
    expect(
      onCard.any((a) => a.answerer.name.startsWith('foreground_report_')),
      isFalse,
    );
  });

  for (final origin in [
    JarvisTurnOrigin.ownerTyped,
    JarvisTurnOrigin.ownerVoice,
  ]) {
    test(
      'each foreground report invokes its own reader once: $origin',
      () async {
        final jarvis = JarvisService.instance;
        for (final (said, words, effects) in [
          ('show me hardware specs', 'FixtureLabs', ['getSystemDiagnostics']),
          ('list my apps', 'Fixture editor', ['getInstalledApps']),
          (
            'show app usage',
            'Fixture app',
            ['hasUsageStatsPermission', 'getAppUsageStats'],
          ),
          ('system status', 'Battery is at 49%', ['getBatteryStatus']),
        ]) {
          calls.clear();
          await jarvis
              .processCommand(said, origin: origin)
              .timeout(const Duration(seconds: 8));
          expect(jarvis.lastJarvisSpeech, contains(words), reason: said);
          // Typed startup can query battery while setting up the first turn.
          // Ignore only that independent initial reading, not duplicate reads
          // from the report being exercised.
          final observed = said == 'system status'
              ? calls
              : calls.where((method) => method != 'getBatteryStatus').toList();
          expect(observed, effects, reason: said);
        }
      },
    );
  }

  test(
    'usage access failure does not claim the system window opened',
    () async {
      allowed = false;
      for (final result in [true, false, null]) {
        opened = result;
        calls.clear();
        final turn = await ForegroundReport.usage.answerer.answer(
          'screen time',
        );
        expect(calls, ['hasUsageStatsPermission', 'openUsageStatsSettings']);
        final speech = turn!.spoken;
        if (result == true) {
          expect(speech, contains('I have opened'));
        } else {
          expect(speech, contains('I could not open'));
          expect(speech, isNot(contains('I have opened')));
        }
      }
    },
  );
}
