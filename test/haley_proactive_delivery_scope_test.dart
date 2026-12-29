import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final service = ProactiveAgentService.instance;
  final night = DateTime(2026, 12, 16, 22, 5);

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'jarvis_auto_speak_enabled': true,
      'proactive_night_mode_prompt': true,
    });
    await SettingsService.instance.refresh();
  });

  test('a locked notice contains no speech payload and cannot arm a yes', () async {
    final due = (await service.due(locked: true, now: night))!;
    expect(due['notice'], contains('Unlock your phone'));
    final offered = await service.told(due['id'] as String);
    expect(due.containsKey('spoken'), isFalse);
    expect(offered, isNull);
  });

  test('a notification receipt is not permission to offer a command on the next yes', () async {
    final due = (await service.due(locked: false, now: night))!;
    expect(due['notice'], isNotEmpty);
    expect(due.containsKey('receipt'), isFalse);
    expect(await service.told(due['id'] as String), isNull);
  });

  test('only the exact spoken receipt can propose the reviewed action once', () async {
    final due = (await service.due(locked: false, forVoice: true, now: night))!;
    final id = due['id'] as String, receipt = due['receipt'] as String;
    expect(due['spoken'], contains('night mode'));
    expect(await service.told(id, voiceReceipt: 'wrong'), isNull);
    expect((await service.told(id, voiceReceipt: receipt))?.goal, 'turn on night mode');
    expect(await service.told(id, voiceReceipt: receipt), isNull);
  });

  test('turning off automatic confirmation stops an issued prompt from arming yes', () async {
    final due = (await service.due(locked: false, forVoice: true, now: night))!;
    await (await SharedPreferences.getInstance()).setBool('proactive_voice_confirmation_enabled', false);
    expect(await service.told(due['id'] as String, voiceReceipt: due['receipt'] as String), isNull);
  });

  test('turning proactive speech off invalidates its pending voice receipt', () async {
    final due = (await service.due(locked: false, forVoice: true, now: night))!;
    await (await SharedPreferences.getInstance()).setBool('jarvis_auto_speak_enabled', false);
    expect(await service.told(due['id'] as String, voiceReceipt: due['receipt'] as String), isNull);
  });
}