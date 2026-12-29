import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

void main() {
  testWidgets('folder statuses do not report empty for denied or locked', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(820, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const folder = MethodChannel('haley/files');
    var phase = 'LOCKED';
    bus.setMockMethodCallHandler(folder, (call) async {
      expect(call.method, 'listSelectedFolder');
      if (phase != 'OK') throw PlatformException(code: phase);
      return {'items': <Object>[]};
    });
    addTearDown(() => bus.setMockMethodCallHandler(folder, null));
    await tester.pumpWidget(
      MaterialApp(
        home: HaleyDocumentScreen(workspace: HaleyDocumentWorkspace()),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Unlock the phone to check the approved folder.'),
      findsOneWidget,
    );
    expect(find.text('No documents in that folder.'), findsNothing);
    phase = 'FOLDER_REQUIRED';
    await tester.tap(find.text('Check folder again'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Choose or reapprove one'), findsOneWidget);
    expect(find.text('No documents in that folder.'), findsNothing);
    phase = 'OK';
    await tester.tap(find.text('Check folder again'));
    await tester.pumpAndSettle();
    expect(find.text('No documents in that folder.'), findsOneWidget);
  });

  testWidgets('later folder status wins over stale names after resume', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(820, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const folder = MethodChannel('haley/files');
    final old = Completer<Map<String, Object>>();
    var reads = 0;
    bus.setMockMethodCallHandler(folder, (call) async {
      expect(call.method, 'listSelectedFolder');
      if (++reads == 1) return old.future;
      throw PlatformException(code: 'REVOKED');
    });
    addTearDown(() => bus.setMockMethodCallHandler(folder, null));
    await tester.pumpWidget(
      MaterialApp(
        home: HaleyDocumentScreen(workspace: HaleyDocumentWorkspace()),
      ),
    );
    await tester.pump();
    final observer =
        tester.state(find.byType(HaleyDocumentScreen))
            as WidgetsBindingObserver;
    observer.didChangeAppLifecycleState(AppLifecycleState.paused);
    observer.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('Choose or reapprove one'), findsOneWidget);
    old.complete({
      'items': [
        {'name': 'Old-private.pdf'},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('Old-private.pdf'), findsNothing);
    expect(find.textContaining('Choose or reapprove one'), findsOneWidget);
  });
}
