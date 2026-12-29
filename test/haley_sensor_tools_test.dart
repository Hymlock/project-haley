import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/screens/haley_sensors_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// B34: the uses gallery lists the measuring tools by what people want, each opening the sensor's own page.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the tools sit with the uses and open the sensor page', (t) async {
    await t.pumpWidget(MaterialApp(home: SensorUsesScreen(desk: SensorDesk(fetch: (_, __, ___, ____) async => {}))));
    await t.pump(const Duration(milliseconds: 300));
    for (final name in ['Spirit level', 'Light check', 'Metal and magnet sweep', 'Altitude estimate', 'Charging power', 'Steps']) {
      await t.scrollUntilVisible(find.text(name), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text(name), findsOneWidget, reason: name);
    }
    await t.ensureVisible(find.text('Altitude estimate'));
    await t.pump();
    await t.tap(find.text('Altitude estimate'));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(SensorPage), findsOneWidget);
  });

  test('each tool opens by its name too, to the same page the list opens', () {
    for (final (words, page, key) in [
      ('open the ready-made uses', AppPage.sensorUses, null),
      ('open the light check', AppPage.lightCheck, 'light_lux'),
      ('open the metal detector', AppPage.metalSweep, 'magnetic_ut'),
      ('open the altimeter', AppPage.altimeter, 'pressure_hpa'),
      ('show the charging power', AppPage.chargingPower, 'battery_w'),
      ('open my step counter', AppPage.stepCounter, 'steps_total'),
    ]) {
      expect(HaleyAppControl.match(words), isA<OpenPage>().having((p) => p.page, 'page', page), reason: words);
      final screen = haleyAppPage(page);
      if (key == null) {
        expect(screen, isA<SensorUsesScreen>());
      } else {
        expect(screen, isA<SensorPage>().having((p) => p.entry.key, 'key', key), reason: words);
      }
    }
    for (final words in ['show me the steps', 'show my next steps', 'show my altitude']) {
      final m = HaleyAppControl.match(words);
      expect(m is OpenPage && {AppPage.stepCounter, AppPage.altimeter}.contains(m.page), isFalse, reason: words);
    }
    for (final words in ['open ready-made uses', 'open the ready made uses', 'show me the light check']) {
      expect(firstSliceAnswerers().where((a) => a.wants(words)).first.answerer.name, 'app control', reason: words);
    }
    for (final words in ['open the light check', 'open the light meter']) {
      expect(firstSliceAnswerers(withoutScreen: true).where((a) => a.wants(words)).map((a) => a.answerer.name), isNot(contains('smart_home')), reason: words);
    }
    expect(HaleyAppControl.match('turn on the flashlight'), isNot(isA<OpenPage>().having((p) => p.page, 'page', AppPage.lightCheck)));
  });
}
