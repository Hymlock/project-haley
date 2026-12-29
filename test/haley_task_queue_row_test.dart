import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/services/haley_work.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// B37 (owner, Dec 8: everything with a progress bar is in the queue card): a task Haley works
/// in other apps is a row there while it runs, under a plain title, and gone when it ends.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  _cardRule();
  test('a task in other apps that takes a while is in the queue card, then leaves it', () async {
    SharedPreferences.setMockInitialValues({});
    final bus = binding.defaultBinaryMessenger;
    const screen = MethodChannel('com.privateagent/accessibility');
    const models = MethodChannel('haley/models');
    var actions = 0;
    final rows = <String>[];
    bus.setMockMethodCallHandler(screen, (c) async {
      switch (c.method) {
        case 'screenMark':
          return actions;
        case 'dumpScreen':
          return [{'index': 1, 'text': 'Page $actions', 'packageName': 'demo'}];
        case 'pressKey':
          await Future<void>.delayed(const Duration(milliseconds: 500));
          actions++;
          return true;
        default:
          return true;
      }
    });
    bus.setMockMethodCallHandler(models, (c) async {
      rows.add(c.method == 'progressStart' ? 'start ${(c.arguments as Map)['title']}' : c.method);
      return null;
    });
    addTearDown(() {
      bus.setMockMethodCallHandler(screen, null);
      bus.setMockMethodCallHandler(models, null);
    });
    final result = await TaskExecutor.instance.executeTask('go back three times then go home');
    expect(result, TaskStatus.success);
    expect(rows.where((r) => r.startsWith('start')), ['start Working in your apps']);
    expect(rows.last, 'progressClose');
  });
}

void _cardRule() {
  test('the queue card lists one short job only after 30 seconds; downloads and several at once at once', () {
    Map<String, Object?> w(String key, int s) => {'key': key, 'title': key, 'seconds': s};
    expect(HaleyWork.forCard([w('dart-1', 3)]), isEmpty);
    expect(HaleyWork.forCard([w('dart-1', 31)]), hasLength(1));
    expect(HaleyWork.forCard([w('download-x', 1)]), hasLength(1));
    expect(HaleyWork.forCard([w('warming', 0)]), hasLength(1), reason: 'her model getting ready reports no time');
    expect(HaleyWork.forCard([w('dart-1', 1), w('work-2', 2)]), hasLength(2));
    expect(HaleyWork.forCard([w('dart-1', 1)], runShowing: true), hasLength(1));
  });
}
