import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/jarvis_owner_memory_panel.dart';
import 'package:private_agent/services/owner_memory.dart';

void main() {
  testWidgets('load refusal is not replaced by a ready status', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: JarvisOwnerMemoryPanel(
            openMemory: () async => throw StateError('unavailable'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Load store'));
    await tester.pumpAndSettle();
    expect(find.text('Could not open sealed memory.'), findsOneWidget);
    expect(find.textContaining('Sealed memory ready.'), findsNothing);
  });

  testWidgets('leaving while load is pending causes no disposed state update', (
    tester,
  ) async {
    final pending = Completer<OwnerMemory>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: JarvisOwnerMemoryPanel(openMemory: () => pending.future),
        ),
      ),
    );
    await tester.tap(find.text('Load store'));
    await tester.pumpWidget(const SizedBox());
    pending.completeError(StateError('late failure'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
