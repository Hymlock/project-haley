import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.privateagent/accessibility');
  final service = ScreenAutomationService.instance;

  test('packaged but disabled is different from missing', () async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      return call.method == 'isAccessibilityPackaged';
    });
    expect(await service.isAccessibilityPackaged(), isTrue);
    expect(await service.isServiceEnabled(), isFalse);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    expect(await service.isAccessibilityPackaged(), isFalse);
  });

  test('typed screen-only task stops before screen access when disabled', () async {
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    SharedPreferences.setMockInitialValues({});
    final executor = TaskExecutor.instance;
    final status = await executor.executeTask('Scroll down on the current screen');
    expect(status, TaskStatus.failed);
    expect(executor.logs.map((line) => line.text), contains(contains('Screen control is unavailable')));
    expect(calls, ['isServiceEnabled']);
  });
}
