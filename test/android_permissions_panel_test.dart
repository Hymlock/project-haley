import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:private_agent/screens/settings/permission_setup_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_rows.dart';
import 'package:private_agent/screens/settings/permissions_screen.dart';
import 'package:private_agent/services/permission_manager_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PermissionList extends ChangeNotifier implements PermissionManagerService {
  @override
  bool get isLoading => loading;
  bool loading = false;
  @override
  int get grantedCount => calendarAllowed ? 2 : 1;
  @override
  int get totalCount => 2;
  @override
  List<AppPermissionInfo> get permissions => [
    AppPermissionInfo(type: AppPermissionType.calendar, title: 'Calendar',
      description: 'Read only', icon: Icons.calendar_today, isGranted: calendarAllowed,
      isSystemSettingsOnly: true, statusLabel: calendarAllowed ? 'Allowed' : 'Off'),
    const AppPermissionInfo(type: AppPermissionType.photos, title: 'Photos',
      description: 'Android photo access', icon: Icons.photo, isGranted: true,
      isSystemSettingsOnly: true, statusLabel: 'Selected photos'),
  ];
  final requested = <AppPermissionType>[];
  @override Future<bool> requestPermission(AppPermissionType type) async {
    requested.add(type);
    return false;
  }
  bool calendarAllowed = false;
  bool calendarAllowedInAndroid = false;
  @override Future<void> refresh() async {
    calendarAllowed = calendarAllowedInAndroid;
    notifyListeners();
  }
  @override dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  testWidgets('one permissions page shows calendar and photo scope even if access is already selected', (t) async {
    SharedPreferences.setMockInitialValues({});
    final list = _PermissionList();
    addTearDown(list.dispose);
    await t.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.runAsync(() => SettingsService.instance.keysLoaded.timeout(const Duration(seconds: 2), onTimeout: () {}));
    await t.pumpWidget(MaterialApp(home: PermissionsScreen(service: list)));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Calendar'), 240);
    expect(find.text('Off'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Photos'), 160);
    expect(find.text('Selected photos'), findsOneWidget);
    final openPhoto = find.descendant(
      of: find.ancestor(of: find.text('Photos'), matching: find.byType(HaleyRow)),
      matching: find.text('Change'));
    await t.ensureVisible(openPhoto);
    await t.pumpAndSettle();
    await t.tap(openPhoto);
    expect(list.requested, [AppPermissionType.photos]);

    const port = MethodChannel('com.local.haley/permission_setup');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(port, (call) async => switch (call.method) {
      'state' => {'calendar': false, 'photos': true, 'photosScope': 'selected', 'shell': false},
      'package' => 'com.hymlockgroves.haley',
      _ => null,
    });
    addTearDown(() => messenger.setMockMethodCallHandler(port, null));
    t.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(0);
    await t.pumpAndSettle();
    await t.tap(find.text('Guided setup'));
    await t.pumpAndSettle();
    expect(find.byType(PermissionSetupScreen), findsOneWidget);
    expect(find.text('Permissions and switches'), findsOneWidget);
    expect(find.text('Set up permissions'), findsNothing);
    final pc = find.byTooltip('PC permission guide');
    await t.tap(pc);
    await t.pumpAndSettle();
    expect(find.textContaining('HALEY-PC-PERMISSIONS-GUIDE.md'), findsOneWidget);
    expect(find.text('Haley package on this phone: com.hymlockgroves.haley'), findsOneWidget);
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.byType(PermissionSetupScreen), findsNothing);
    expect(find.text('Guided setup'), findsOneWidget);
  });

  testWidgets('every button on the page stands in one column, at normal and large text', (t) async {
    SharedPreferences.setMockInitialValues({});
    final list = _PermissionList();
    addTearDown(list.dispose);
    await t.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.runAsync(() => SettingsService.instance.keysLoaded.timeout(const Duration(seconds: 2), onTimeout: () {}));
    for (final size in const [1.0, 1.6]) {
      await t.pumpWidget(MaterialApp(
        key: ValueKey(size),
        home: MediaQuery(data: MediaQueryData(textScaler: TextScaler.linear(size), size: const Size(400, 800)), child: PermissionsScreen(service: list)),
      ));
      await t.pumpAndSettle();
      final lefts = <double>{}, rights = <double>{};
      for (var i = 0; i < 30; i++) {
        for (final row in find.byType(HaleyRow).evaluate()) {
          final b = find.descendant(of: find.byWidget(row.widget), matching: find.byType(HaleyButton));
          if (b.evaluate().length != 1) continue;
          lefts.add(t.getTopLeft(b).dx.roundToDouble());
          rights.add(t.getTopRight(b).dx.roundToDouble());
        }
        await t.drag(find.byType(Scrollable).first, const Offset(0, -300));
        await t.pumpAndSettle();
      }
      expect(lefts, hasLength(1));
      expect(rights, hasLength(1));
    }
  });

  testWidgets('coming back from Android leaves the page where it was', (t) async {
    SharedPreferences.setMockInitialValues({});
    final list = _PermissionList();
    addTearDown(list.dispose);
    await t.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.runAsync(() => SettingsService.instance.keysLoaded.timeout(const Duration(seconds: 2), onTimeout: () {}));
    await t.pumpWidget(MaterialApp(home: PermissionsScreen(service: list)));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Calendar'), 240);
    await t.pumpAndSettle();
    double at() => t.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
    final was = at();
    expect(was, greaterThan(200));
    list.loading = true;
    list.refresh();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    list.loading = false;
    list.refresh();
    await t.pumpAndSettle();
    expect(at(), was);
  });

  testWidgets('Android settings return refreshes grants independently; restart does not speak again', (t) async {
    final now = DateTime.now();
    SharedPreferences.setMockInitialValues({
      'ai_use_system_prompt': true,
      'haley_auto_greeting_local_day': now.year * 10000 + now.month * 100 + now.day,
    });
    await SettingsService.instance.init();
    final list = _PermissionList();
    addTearDown(list.dispose);
    await t.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final originalLifecycle = t.binding.lifecycleState;
    addTearDown(() {
      if (originalLifecycle != null) t.binding.handleAppLifecycleStateChanged(originalLifecycle);
    });
    await t.runAsync(() => SettingsService.instance.keysLoaded.timeout(const Duration(seconds: 2), onTimeout: () {}));
    await t.pumpWidget(MaterialApp(home: PermissionsScreen(service: list)));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Calendar'), 240);
    expect(find.text('Off'), findsOneWidget);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    list.calendarAllowedInAndroid = true;
    expect(find.text('Off'), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('Allowed'), findsOneWidget);
    expect(find.text('Selected photos'), findsOneWidget);

    final assistant = JarvisService.instance;
    ProactiveAgentService.instance.stopProactiveMonitor();
    final speech = assistant.lastJarvisSpeech;
    final phase = assistant.phase;
    // Same call as the home screen makes when a fresh app instance is initialized.
    await assistant.speakGreeting();
    expect(assistant.lastJarvisSpeech, speech);
    expect(assistant.phase, phase);
  });

  test('both permission pages show one count, and a folder not chosen is not a missing permission', () {
    final state = <String, Object?>{'microphone': true, 'camera': false, 'allFiles': true, 'shizuku': false, 'shizukuInstalled': false};
    expect(permissionSetupCount(state), (on: 2, all: 3));
    expect(permissionSetupCount({...state, 'camera': true, 'shizuku': true, 'shizukuInstalled': true}), (on: 4, all: 4));
  });
}
