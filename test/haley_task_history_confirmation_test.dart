import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/screens/history/task_history_screen.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('swipe and button both require explicit delete approval', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final entries = TaskExecutor.instance.historyEntries;
    addTearDown(entries.clear);
    entries.add(
      TaskHistoryEntry(
        id: 'example',
        goal: 'Example task',
        status: TaskStatus.success,
        steps: 1,
        startedAt: DateTime(2026),
      ),
    );
    await tester.pumpWidget(const MaterialApp(home: TaskHistoryScreen()));
    await tester.drag(find.byType(Dismissible), const Offset(-720, 0));
    await tester.pumpAndSettle();
    expect(find.text('Delete this task run?'), findsOneWidget);
    expect(entries.single.id, 'example');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(entries.single.id, 'example');
    await tester.tap(find.text('Example task'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete run'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this task run?'), findsOneWidget);
    expect(entries.single.id, 'example');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(entries, isEmpty);
  });
}
