import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_wake_settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('com.local.haley/local_voice');
  var running = false;
  var permissionsGranted = true;
  final calls = <String>[];

  setUp(() {
    running = false;
    permissionsGranted = true;
    calls.clear();
    for (final channel in [
      'com.privateagent/speech',
      'com.privateagent/accessibility',
      'flutter_tts',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            MethodChannel(channel),
            (call) async => true,
          );
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'wakeStatus':
              return {'available': true, 'label': 'Hey Haley'};
            case 'backgroundWakeStatus':
              return {
                'running': running,
                'status': running
                    ? 'Listening locally.'
                    : 'Background wake is off.',
              };
            case 'lockedWake':
              throw PlatformException(code: 'not_supported');
            case 'stopBackgroundWake':
              running = false;
              return true;
            case 'startBackgroundWake':
              running = true;
              return true;
            case 'cancelWakePhrase':
              return null;
            default:
              throw PlatformException(code: 'unexpected', message: call.method);
          }
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/permissions/methods'),
          (call) async {
            calls.add('permission:${call.method}');
            if (call.method == 'checkPermissionStatus') {
              return permissionsGranted ? 1 : 0;
            }
            if (call.method == 'requestPermissions') {
              return {
                for (final permission in call.arguments as List)
                  permission: permissionsGranted ? 1 : 0,
              };
            }
            return null;
          },
        );
  });
  tearDown(() {
    for (final channel in [
      'com.privateagent/speech',
      'com.privateagent/accessibility',
      'flutter_tts',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), null);
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/permissions/methods'),
          null,
        );
  });

  testWidgets(
    'opening settings never starts background recording',
    (tester) async {
      // A tall screen: the longer settings text (Dec 30) put the button below the first page.
      tester.view.physicalSize = const Size(1080, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: HaleyWakeSettingsScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Start background wake'), findsOneWidget);
      expect(calls, isNot(contains('startBackgroundWake')));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(calls, isNot(contains('stopBackgroundWake')));
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'explicit Start requests background wake once after permissions',
    (tester) async {
      // A tall screen: the longer settings text (Dec 30) put the button below the first page.
      tester.view.physicalSize = const Size(1080, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: HaleyWakeSettingsScreen()),
      );
      await tester.pumpAndSettle();
      expect(calls, isNot(contains('startBackgroundWake')));
      await tester.ensureVisible(find.text('Start background wake'));
      await tester.pump();
      await tester.tap(find.text('Start background wake'));
      await tester.pumpAndSettle();
      expect(
        calls.where((value) => value == 'startBackgroundWake'),
        hasLength(1),
        reason:
            '${calls.join(", ")} / ${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).join(" / ")}',
      );
      expect(find.text('Stop background wake'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'denied permission never requests background wake',
    (tester) async {
      permissionsGranted = false;
      // A tall screen: the longer settings text (Dec 30) put the button below the first page.
      tester.view.physicalSize = const Size(1080, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: HaleyWakeSettingsScreen()),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Start background wake'));
      await tester.pump();
      await tester.tap(find.text('Start background wake'));
      await tester.pumpAndSettle();
      expect(calls, isNot(contains('startBackgroundWake')));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'active background wake disables phrase trial and explicit Stop turns it off',
    (tester) async {
      running = true;
      // A tall screen: the longer settings text (Dec 30) put the button below the first page.
      tester.view.physicalSize = const Size(1080, 8000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MaterialApp(home: HaleyWakeSettingsScreen()),
      );
      await tester.pumpAndSettle();
      final scroller = find.byWidgetPredicate(
        (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
      );
      await tester.scrollUntilVisible(find.text('Test phrase'), 140, scrollable: scroller);
      final trial = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Test phrase'),
      );
      expect(trial.onPressed, isNull);
      await tester.scrollUntilVisible(find.text('Stop background wake'), -140, scrollable: scroller);
      await tester.tap(find.text('Stop background wake'));
      await tester.pumpAndSettle();
      expect(
        calls.where((value) => value == 'stopBackgroundWake'),
        hasLength(1),
      );
      expect(find.text('Start background wake'), findsOneWidget);
      expect(calls, isNot(contains('startBackgroundWake')));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );
}
