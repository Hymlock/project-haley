import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('partial or unbounded navigation stays with the planner', () {
    expect(TaskStep.navigation('go back then send an email', 5), isNull);
    expect(TaskStep.navigation('go back three times then go home', 3), isNull);
    expect(TaskStep.navigation('scroll down then scroll up', 5), hasLength(2));
  });
  test(
    'three successful actions observe the changed screen between steps',
    () async {
      SharedPreferences.setMockInitialValues({});
      final bus = binding.defaultBinaryMessenger;
      const screen = MethodChannel('com.privateagent/accessibility');
      const model = MethodChannel('com.local.haley/embedded_chat');
      var calls = 0, actions = 0;
      bus.setMockMethodCallHandler(screen, (c) async {
        switch (c.method) {
          case 'screenMark':
            return actions;
          case 'dumpScreen':
            return [
              {'index': 1, 'text': 'Page $actions', 'packageName': 'demo'},
            ];
          case 'pressKey':
            actions++;
            return true;
          default:
            return true;
        }
      });
      bus.setMockMethodCallHandler(model, (c) async {
        if (c.method == 'beginPlanner') return 1;
        if (c.method == 'plan') {
          calls++;
          final action = calls < 3
              ? 'press_back'
              : calls == 3
              ? 'press_home'
              : 'done';
          return {'reply': '{"action":"$action","params":{}}', 'timing': {}};
        }
        return null;
      });
      addTearDown(() {
        bus.setMockMethodCallHandler(screen, null);
        bus.setMockMethodCallHandler(model, null);
      });
      final clock = Stopwatch()..start();
      final result = await TaskExecutor.instance.executeTask(
        'go back twice then go home',
      );
      print(
        'Three actions: $actions, planner calls: $calls, elapsed ${clock.elapsedMilliseconds} ms',
      );
      expect(result, TaskStatus.success);
      expect(actions, 3);
      expect(calls, 0);
    },
  );
}
