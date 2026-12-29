import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_clear_conversation_button.dart';

void main() {
  testWidgets('only Clear history erases the conversation list', (
    tester,
  ) async {
    int calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HaleyClearConversationButton(
            clear: () async {
              calls++;
            },
          ),
        ),
      ),
    );
    final button = find.text('Clear this list');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Clear conversation history?'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear history'));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
}
