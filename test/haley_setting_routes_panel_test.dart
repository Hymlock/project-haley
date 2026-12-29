import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_learned_settings.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/widgets/haley_setting_routes_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The owner's switch and the list of routes, as the owner sees and presses them.

Widget host(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  setUp(() => HaleySettingBridge.builtForTest = true);
  tearDown(() => HaleySettingBridge.builtForTest = null);

  testWidgets('both switches are on by default and are one decision', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(host(const Column(children: [HaleyDirectRoutesSwitch(), HaleyLearnRoutesSwitch()])));
    await tester.pumpAndSettle();
    const direct = ValueKey('haley-direct-routes'), learn = ValueKey('haley-learn-routes');
    List<bool> shown() => [for (final k in [direct, learn]) tester.widget<SwitchListTile>(find.byKey(k)).value];
    Future<void> press(Key k) async {
      await tester.tap(find.byKey(k));
      await tester.pumpAndSettle();
    }

    expect(shown(), [true, true]);
    await press(learn);
    expect(shown(), [true, false], reason: 'the built-in list stays');
    await press(learn);
    expect(shown(), [true, true], reason: 'just the switch: no question');
    await press(direct);
    expect(shown(), [false, false]);
    await press(direct);
    expect(shown(), [true, false]);
    await press(direct);
    await press(learn);
    expect(shown(), [true, true], reason: 'learning turns direct routes on');
    expect(await HaleyLearnedSettings.on() && await HaleySettingBridge.open(), isTrue);
  });

  testWidgets('the list says what each route really is, and Remove removes it', (tester) async {
    Map<String, Object?> row(String name, {bool proven = false, bool screenOnly = false}) => {
          'label': name.replaceAll('_', ' '), 'table': 'system', 'name': name, 'a': '0', 'b': '1', 'build': 'b', 'at': 1,
          if (proven) 'proven': true,
          if (screenOnly) 'screenOnly': true,
        };
    SharedPreferences.setMockInitialValues({
      'haley_learned_settings_v1': jsonEncode([row('reading_mode', proven: true), row('night_tint'), row('pocket_mode', screenOnly: true)]),
      'haley_setting_routes_proven_v1': jsonEncode({
        'dark_theme': {'build': 'b', 'at': 1, 'watched': true}
      }),
    });
    await tester.pumpWidget(host(const HaleySettingRoutesList()));
    await tester.pumpAndSettle();
    expect(find.text('4 on this phone'), findsOneWidget);
    expect(find.textContaining('The switch followed it'), findsOneWidget);
    expect(find.textContaining('tries it the next time'), findsOneWidget);
    expect(find.textContaining('did not follow'), findsOneWidget);
    expect(find.textContaining('the phone itself reported the change, and you saw it'), findsOneWidget);
    expect(find.textContaining('erified'), findsNothing, reason: 'a watched test is never called verified');

    await tester.tap(find.byKey(const ValueKey('haley-setting-route-remove-system/reading_mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('haley-setting-route-remove-dark_theme')));
    await tester.pumpAndSettle();
    expect(find.text('2 on this phone'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('haley_learned_settings_v1'), isNot(contains('reading_mode')));
    expect(prefs.getString('haley_setting_routes_proven_v1'), isNot(contains('dark_theme')));
  });

  testWidgets('with nothing learned it says she finds them by herself', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(host(const HaleySettingRoutesList()));
    await tester.pumpAndSettle();
    expect(find.textContaining('by herself'), findsOneWidget);
  });
}
