import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_rows.dart';
import 'package:private_agent/screens/settings/haley_default_assistant_card.dart';

void main() {
  const channel = MethodChannel('com.local.haley/assistant_role');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('does not present selected until Android reports it', (
    tester,
  ) async {
    var state = 'inactive';
    var opens = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'status') return state;
      if (call.method == 'openSettings') {
        opens++;
        return true;
      }
      throw StateError(call.method);
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HaleyDefaultAssistantCard())),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Haley is not selected as your default assistant.'),
      findsOneWidget,
    );
    expect(opens, 0);
    await tester.tap(find.byType(HaleyButton));
    await tester.pumpAndSettle();
    expect(opens, 1);
    expect(
      find.text('Haley is not selected as your default assistant.'),
      findsOneWidget,
    );
    state = 'active';
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(
      find.text('Haley is selected as your default assistant.'),
      findsOneWidget,
    );
  });

  testWidgets('unavailable picker provides a manual path', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'status') throw PlatformException(code: 'unavailable');
      return false;
    });
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HaleyDefaultAssistantCard())),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Could not verify Android’s assistant choice.'),
      findsOneWidget,
    );
    await tester.tap(find.byType(HaleyButton));
    await tester.pumpAndSettle();
    expect(find.textContaining('Digital assistant app.'), findsOneWidget);
  });
}
