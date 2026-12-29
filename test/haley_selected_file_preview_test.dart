import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_files_screen.dart';
import 'package:private_agent/services/haley_files_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('Only a picked approved file gets a preview; revocation and stale selection remove it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    HaleyFilesView.instanceForTest = null;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final picks = <Map<Object?, Object?>>[];
    var grant = true;
    Completer<Map<String, Object?>>? delayed;
    for (final name in ['shizuku_api', 'haley/hearing', 'haley/files']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (name == 'shizuku_api') return false;
        if (name != 'haley/files') return null;
        switch (call.method) {
          case 'access': return {'allFiles': true};
          case 'listTree': return {'items': [
            {'path': 'one.txt', 'directory': false, 'openKey': List.filled(64, 'a').join()},
            {'path': 'two.txt', 'directory': false, 'openKey': List.filled(64, 'b').join()},
          ]};
          case 'selectedPreview':
            picks.add(Map<Object?, Object?>.from(call.arguments as Map));
            if (delayed != null) return delayed.future;
            return {'generation': 1, 'epoch': 2, 'text': 'Selected local text'};
          case 'selectedPreviewValid': return grant;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    await tester.pumpWidget(const MaterialApp(home: HaleyFilesScreen(initialPath: HaleyFilesView.approved)));
    await tester.pumpAndSettle();
    expect(find.text('one.txt'), findsOneWidget);
    expect(picks, isEmpty);
    await tester.tap(find.text('one.txt'));
    await tester.pumpAndSettle();
    expect(picks.single['path'], 'one.txt');
    expect(picks.single['openKey'], List.filled(64, 'a').join());
    expect(find.text('Selected local text'), findsOneWidget);
    grant = false;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Selected local text'), findsNothing);
    grant = true;
    await tester.tap(find.text('one.txt')); // deselect
    await tester.pumpAndSettle();
    delayed = Completer<Map<String, Object?>>();
    await tester.tap(find.text('two.txt'));
    await tester.pump();
    expect(picks.last['path'], 'two.txt');
    expect(picks.last['openKey'], List.filled(64, 'b').join());
    await tester.tap(find.text('two.txt')); // remove selection during read
    delayed.complete({'generation': 1, 'epoch': 2, 'text': 'Stale text'});
    await tester.pumpAndSettle();
    expect(find.text('Stale text'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
