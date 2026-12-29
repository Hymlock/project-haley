import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/jarvis_settings_screen.dart';
import 'package:private_agent/screens/settings/settings_screen.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:private_agent/widgets/air_gestures_hud_widget.dart';
import 'package:private_agent/widgets/haley_shelf.dart';
import 'package:private_agent/widgets/haley_sphere.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pictures of the pages that share one design, so a change to it is seen. Real letters, from the
/// Flutter that runs the tests. Renew with: flutter test --update-goldens test/haley_ui_goldens_test.dart
void main() {
  setUpAll(() async {
    final fonts = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    for (final (family, files) in [('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']), ('MaterialIcons', ['MaterialIcons-Regular.otf'])]) {
      final loader = FontLoader(family);
      for (final f in files) {
        loader.addFont(File('$fonts/$f').readAsBytes().then(ByteData.sublistView));
      }
      await loader.load();
    }
  });

  Future<void> show(WidgetTester t, Widget child, {double height = 900, bool light = false}) async {
    t.view.physicalSize = Size(400, height);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init();
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: light ? AppTheme.light() : AppTheme.dark(),
      builder: (c, app) => MediaQuery(data: MediaQuery.of(c).copyWith(disableAnimations: true), child: app!),
      home: child,
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> like(String name) => expectLater(find.byType(MaterialApp), matchesGoldenFile('goldens/$name.png'));

  testWidgets('sphere: the six states', (t) async {
    final quiet = ValueNotifier<List<double>>([0, 0, 0]);
    await show(
      t,
      ColoredBox(
        color: Colors.black,
        child: Wrap(children: [
          for (final (i, c) in const [0xff6fabff, 0xff00e5ff, 0xffbd93ff, 0xff5dfbc1, 0xffebdb90, 0xffffb347].indexed)
            SizedBox.square(
              dimension: 200,
              child: HaleySphere(color: Color(c), speed: 1, listening: i == 1, speaking: i == 4, working: i == 3, progress: i == 3 ? .6 : null, bands: quiet),
            ),
        ]),
      ),
      height: 600,
    );
    await like('sphere_states');
  });

  testWidgets('settings, dark', (t) async {
        // Show the existing sync tile and still leave room for backup below it.
    await show(t, const SettingsScreen(), height: 3300);
    await like('settings_dark');
  });

  testWidgets('settings found by search, light', (t) async {
    await show(t, const SettingsScreen(), light: true);
    await t.enterText(find.byKey(const ValueKey('settings-search')), 'theme');
    await t.pump();
    await like('settings_search_light');
  });

  testWidgets('shelf, open', (t) async {
    await show(t, Scaffold(backgroundColor: Colors.black, body: HaleyShelf(openPage: (_) async => true, say: (_) {})));
    await t.tap(find.byKey(const ValueKey('haley-shelf-handle')));
    await t.pumpAndSettle();
    await like('shelf_open');
  });

  for (final page in ['voice', 'personality', 'memory', 'proactive', 'workflows', 'phone']) {
    testWidgets('settings page: $page', (t) async {
      await show(t, JarvisSettingsScreen(open: page), height: 2200);
      await like('settings_$page');
    });
  }

  testWidgets('a tool dialog', (t) async {
    await show(t, const Scaffold(body: AirGesturesHudWidget()));
    await like('air_gestures');
  });
}
