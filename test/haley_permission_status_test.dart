import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/screens/settings/permission_setup_screen.dart';
import 'package:private_agent/services/haley_files_access.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  const port = MethodChannel('com.local.haley/permission_setup');

  testWidgets('guided Photos stays actionable for both selected and full access', (tester) async {
    await tester.binding.setSurfaceSize(const Size(820, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var scope = 'selected';
    final opened = <String>[];
    bus.setMockMethodCallHandler(port, (call) async {
      if (call.method == 'state') return {'photos': true, 'photosScope': scope};
      if (call.method == 'open') {
        opened.add(call.arguments as String);
        scope = 'full';
        return 'prompt';
      }
      return null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(port, null));
    await tester.pumpWidget(MaterialApp(home: PermissionSetupScreen(
      readFileAccess: () async => (running: false, allowed: false, enabled: false),
    )));
    await tester.pumpAndSettle();
    final selected = find.textContaining('Selected photos');
    await tester.ensureVisible(selected);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    final full = find.textContaining('All photos');
    expect(full, findsOneWidget);
    await tester.tap(full);
    await tester.pumpAndSettle();
    expect(opened, ['photos', 'photos']);
    await tester.pumpWidget(const SizedBox());
  });

  // Motorola on Android 12, Dec 12: no notification permission there, so Android answers
  // "granted" with no dialog. The tap must still lead somewhere while the check says off.
  testWidgets('a permission this Android has no dialog for opens its page', (tester) async {
    await tester.binding.setSurfaceSize(const Size(820, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const asks = MethodChannel('flutter.baseflow.com/permissions/methods');
    for (final answer in [1, 0]) { // granted, denied
      final opened = <String>[];
      bus.setMockMethodCallHandler(asks, (call) async =>
          {for (final p in call.arguments as List) p as int: answer});
      bus.setMockMethodCallHandler(port, (call) async {
        if (call.method == 'state') return {'sdk': 31, 'notifications': opened.isNotEmpty};
        if (call.method != 'open') return null; // no shell here
        opened.add(call.arguments as String);
        return 'list';
      });
      await tester.pumpWidget(MaterialApp(home: PermissionSetupScreen(
        key: ValueKey(answer),
        readFileAccess: () async => (running: false, allowed: false, enabled: false),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask now'));
      await tester.pumpAndSettle();
      expect(opened, ['notifications']);
      expect(find.text('Setup reviewed'), findsOneWidget);
    }
    bus.setMockMethodCallHandler(asks, null);
    bus.setMockMethodCallHandler(port, null);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed state is unknown, then retry shows actual state', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(820, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final oldDiag = HaleyFilesAccess.diagSink;
    HaleyFilesAccess.diagSink = (_) {};
    addTearDown(() => HaleyFilesAccess.diagSink = oldDiag);
    var fail = true;
    bus.setMockMethodCallHandler(port, (call) async {
      expect(call.method, 'state');
      if (fail) throw PlatformException(code: 'unavailable');
      return {'microphone': true, 'camera': null};
    });
    addTearDown(() => bus.setMockMethodCallHandler(port, null));
    await tester.pumpWidget(
      MaterialApp(
        home: PermissionSetupScreen(
          readFileAccess: () async =>
              (running: false, allowed: false, enabled: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Permission status unavailable'), findsOneWidget);
    expect(find.text('All set'), findsNothing);
    fail = false;
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Permission status unavailable'), findsNothing);
    expect(find.text('Some permissions could not be verified'), findsOneWidget);
    expect(find.text('Status unknown'), findsOneWidget);
    expect(find.text('1 of 1 permissions allowed'), findsOneWidget);
  });

  testWidgets(
    'expired watcher offers a read-only check and clears its notice',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(820, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final oldDiag = HaleyFilesAccess.diagSink;
      HaleyFilesAccess.diagSink = (_) {};
      addTearDown(() => HaleyFilesAccess.diagSink = oldDiag);
      var opened = 0;
      bus.setMockMethodCallHandler(port, (call) async {
        if (call.method == 'state') return {'allFiles': false};
        expect(call.method, 'open');
        expect(call.arguments, 'allFiles');
        opened++;
        return 'list';
      });
      addTearDown(() => bus.setMockMethodCallHandler(port, null));
      await tester.pumpWidget(
        MaterialApp(
          home: PermissionSetupScreen(
            readFileAccess: () async =>
                (running: false, allowed: false, enabled: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final open = find.text('Open the page');
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(opened, 1);
      await tester.pump(const Duration(minutes: 10));
      await tester.pumpAndSettle();
      const notice = 'Automatic status checking stopped after 10 minutes.';
      expect(find.text(notice), findsOneWidget);
      await tester.ensureVisible(find.text('Check again'));
      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();
      expect(find.text(notice), findsNothing);
      expect(opened, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
