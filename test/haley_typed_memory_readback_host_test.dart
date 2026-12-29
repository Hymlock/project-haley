import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/home/home_screen.dart';
import 'package:private_agent/services/jarvis_service.dart';

void main() {
  testWidgets('a visible memory review has a separate exact confirm action', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final taps = <String>[];
    final shown = <String>[];
    Future<void> show({required bool armed}) => t.pumpWidget(MaterialApp(
      home: Scaffold(body: TypedMemoryReadBackHost(
        readBack: TypedMemoryReadBack(id: 'synthetic-review', text: 'Forget the synthetic fact?', armed: armed),
        hostIsJarvisMode: true,
        onShown: shown.add,
        onDismiss: (_) {},
        onConfirm: (id) async { taps.add(id); },
      )),
    ));
    await show(armed: false);
    expect(find.text('Forget the synthetic fact?'), findsOneWidget);
    expect(find.text('Confirm'), findsNothing);
    expect(shown, contains('synthetic-review'));
    await show(armed: true);
    await t.tap(find.byKey(const ValueKey('typed-memory-confirm')));
    await t.pump();
    expect(taps, ['synthetic-review']);
  });
}
