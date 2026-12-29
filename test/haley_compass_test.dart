import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/screens/haley_sensors_screen.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_fact_fallback.dart';
import 'package:private_agent/services/haley_sensor_catalog.dart';
import 'package:private_agent/services/haley_sensor_live.dart';

import 'support/haley_both_ways.dart';

class _Pages implements HaleyAppHost {
  final opened = <AppPage>[];
  @override
  Future<bool> openPage(AppPage page) async {
    opened.add(page);
    return true;
  }
}


void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('visual requests open the real Heading page and do not take a spoken sample', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final old = HaleyAppControl.instance.host;
    final pages = _Pages();
    HaleyAppControl.instance.host = pages;
    addTearDown(() => HaleyAppControl.instance.host = old);
    h.answers['com.local.haley/device_facts.answer'] =
        (_) => 'Wrong route: native one-shot sensor';
    await h.screen('open the compass');
    expect(pages.opened, [AppPage.compass]);
    expect(h.trace, isNot(contains('com.local.haley/device_facts.answer')));

    await h.card('open the compass', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.result['launch'], isNull);
    await h.card('open the compass');
    expect(h.result['launch'], 'haley-app');
    expect(h.result['words'], 'open the compass');
    expect(h.trace, isNot(contains('com.local.haley/device_facts.answer')));
    expect(HaleyAppControl.match('open the compass'),
        isA<OpenPage>().having((p) => p.page, 'page', AppPage.compass));
    expect(haleyAppPage(AppPage.compass), isA<SensorPage>().having((p) => p.entry.key, 'key', 'heading_deg'));
    expect(HaleyAppControl.match('which way is north'), isNull);
  });

  test('both surfaces use the real reading path or respond without inventing a bearing', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    const reply = 'The top of the phone points east, about 90 degrees from magnetic north.';
    h.answers['com.local.haley/device_facts.answer'] = (args) =>
        args == 'what direction am I facing' ? reply : null;
    h.facts = (method, [args]) async =>
        method == 'answer' && args == 'what direction am I facing' ? reply : null;
    await h.screen('what direction am I facing');
    expect(h.spoken, reply, reason: h.trace.toString());
    await h.card('what direction am I facing');
    expect(h.spoken, reply);
    await h.card('which way is north');
    expect(h.spoken, contains('reliable magnetic compass reading'));
    expect(HaleyFactFallback.unavailable('where is north korea'), isNull);
  });

  testWidgets('compass stops while covered and discards bad and stale samples', (tester) async {
    final original = SensorLive.instance;
    var listening = 0;
    final readings = StreamController<Object?>.broadcast(
      sync: true,
      onListen: () => listening++,
      onCancel: () => listening--,
    );
    SensorLive.instance = SensorLive(open: (_) => readings.stream);
    addTearDown(() async {
      SensorLive.instance = original;
      await readings.close();
    });
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      home: Scaffold(body: SensorNow('heading_deg', entry: SensorCatalog.of('heading_deg'))),
    ));
    await tester.pump();
    expect(listening, 1);
    readings.add({'k': 'heading_deg', 'a': 3, 'v': [90, 0, 0]});
    await tester.pump();
    expect(find.text('Magnetic north'), findsOneWidget);
    expect(find.byIcon(Icons.navigation_outlined), findsOneWidget);
    readings.add({'k': 'heading_deg', 'a': 1, 'v': [180, 0, 0]});
    await tester.pump();
    expect(find.textContaining('Compass uncertain'), findsOneWidget);
    expect(find.byIcon(Icons.navigation_outlined), findsNothing);
    readings.add({'k': 'heading_deg', 'a': 3, 'v': [90, 0, 0]});
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Waiting for a fresh compass reading.'), findsOneWidget);
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Cover'))));
    await tester.pumpAndSettle();
    expect(listening, 0);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(listening, 1);
    expect(find.byIcon(Icons.navigation_outlined), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(listening, 0);
  });
}
