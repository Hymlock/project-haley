import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_sensors_screen.dart';
import 'package:private_agent/screens/settings/haley_sensor_record_tile.dart';
import 'package:private_agent/services/haley_owner_check.dart';
import 'package:private_agent/services/haley_sensor_catalog.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_insight.dart';
import 'package:private_agent/services/haley_sensor_live.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:shared_preferences/shared_preferences.dart';

final class _DelayedRecordCheck extends HaleyOwnerCheck {
  final entered = Completer<void>();
  final resume = Completer<String?>();

  @override
  Future<String?> stops(String what) {
    if (!entered.isCompleted) entered.complete();
    return resume.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void backgroundAndReturn(WidgetTester tester) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }
  test('UWB explains readiness and the peer requirement', () {
    for (final key in ['uwb_available', 'uwb_ready']) {
      expect(sensorAbout(key), contains('readiness only'));
      expect(sensorAbout(key), contains('second device that shares its UWB address'));
    }
  });
  final opened = <Object>[];
  var alerts = <Object?>[];
  var savedDays = 9;

  setUp(() {
    opened.clear();
    alerts = [];
    savedDays = 9;
    SharedPreferences.setMockInitialValues({});
    SensorLive.instance = SensorLive(open: (args) {
      opened.add(args);
      return Stream.fromIterable([
        {'k': 'light_lux', 'v': [321.0], 'a': 3},
        {'k': 'heading_deg', 'v': [90.0, 0.0, 0.0], 'a': 3},
        {'k': 'steps_total', 'v': [4321.0], 'a': 3},
        {'k': 'speed_ms', 'none': 'Needs the precise Location permission.'},
      ]);
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('haley/sensor_record'), (c) async {
      switch (c.method) {
        case 'forget':
          opened.add('whole-record fixture writer');
          savedDays = 0;
          return 1;
        case 'restartSensorReading':
          opened.add(c.arguments as Object);
          return (c.arguments as Map)['erase'] == true ? 'erased' : 'restarted';
        case 'needsSensorConnect': return false;
        case 'importSteps':
        case 'allowUwb':
          opened.add(c.method);
          return 'Test service response';
        case 'selectedSensor': return '';
        case 'pairedSensors':
          return {'test-address': 'Test strap'};
        case 'chooseSensor':
          opened.add(c.arguments as Object);
          return true;
        case 'capabilities':
          return {'sensor:5': {'has': true}, 'sensor:13': {'has': false}, 'always': {'has': true}};
        case 'status':
          return {'environment': true, 'days': savedDays};
        case 'sensors':
          return [
            {'type': 5, 'name': 'TMD2755 light', 'maker': 'ams', 'kind': 'android.sensor.light', 'powerMa': 0.2, 'range': 60000.0, 'step': 0.01, 'trigger': false},
            {'type': 65540, 'name': 'Tilt thing', 'maker': 'nubia', 'kind': 'nubia.tilt', 'powerMa': 0.1, 'range': 1.0, 'step': 1.0, 'trigger': false},
          ];
        case 'alerts':
          return alerts;
        case 'setAlerts':
          alerts = (c.arguments as Map)['list'] as List;
          return true;
        case 'setBlob' || 'mayAlert':
          return true;
      }
      return null;
    });
  });

  SensorDesk desk() => SensorDesk(
      fetch: (keys, from, to, width) async => {
            for (final k in keys)
              k: [for (var t = from; t.isBefore(to); t = t.add(width)) SensorBin(t, n: 1, mean: 100.0 + t.hour, min: 99, max: 130, inc: 5)],
          },
      mine: (h, at) async => const SensorFindings([
            SensorInsight(InsightKind.together, 'a', 'Light goes with battery temperature.', ['light_lux', 'battery_c'], 0.9, SensorQuery(['light_lux', 'battery_c'], times: SensorTimes.week)),
          ], days: 9, tested: 12));

  Future<void> tall(WidgetTester t, Widget w) async {
    t.view.physicalSize = const Size(412, 6800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: w));
    await t.pumpAndSettle();
  }

  testWidgets('a disposed sensor screen cannot use a late owner check to erase the record', (t) async {
    final oldOwner = HaleyOwnerCheck.instance;
    final check = _DelayedRecordCheck();
    HaleyOwnerCheck.instance = check;
    addTearDown(() => HaleyOwnerCheck.instance = oldOwner);

    Future<void> chooseErase() async {
      final action = find.text('Delete the whole record');
      await t.scrollUntilVisible(action, 700, scrollable: find.byType(Scrollable).first);
      expect(action, findsOneWidget);
      await t.ensureVisible(action);
      await t.tap(action);
      await t.pumpAndSettle();
      final confirm = find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete'));
      expect(confirm, findsOneWidget);
      await t.tap(confirm);
      await t.pumpAndSettle();
    }

    await tall(t, HaleySensorsScreen(desk: desk()));
    await chooseErase();
    expect(check.entered.isCompleted, isTrue);
    await t.tap(find.text('Delete the whole record'));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing, reason: 'the pending action cannot stack a second review');
    expect(opened, isNot(contains('whole-record fixture writer')));

    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('New synthetic screen'))));
    await t.pumpAndSettle();
    expect(find.byType(HaleySensorsScreen), findsNothing);
    check.resume.complete(null);
    await t.pumpAndSettle();
    expect(opened, isNot(contains('whole-record fixture writer')), reason: 'old screen approval expired');

    await tall(t, HaleySensorsScreen(desk: desk()));
    await chooseErase();
    expect(opened.where((e) => e == 'whole-record fixture writer'), hasLength(1));
  });

  testWidgets('returning to Sensors does not revive a whole-record erase review', (t) async {
    final oldOwner = HaleyOwnerCheck.instance;
    final check = _DelayedRecordCheck();
    HaleyOwnerCheck.instance = check;
    addTearDown(() => HaleyOwnerCheck.instance = oldOwner);

    await tall(t, HaleySensorsScreen(desk: desk()));
    Future<void> chooseErase() async {
      final action = find.text('Delete the whole record');
      await t.scrollUntilVisible(action, 700, scrollable: find.byType(Scrollable).first);
      await t.tap(action);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Delete'));
      await t.pumpAndSettle();
    }

    await chooseErase();
    expect(check.entered.isCompleted, isTrue);
    final nav = Navigator.of(t.element(find.byType(HaleySensorsScreen)));
    final other = nav.push<void>(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Other synthetic screen')),
    ));
    await t.pumpAndSettle();
    expect(find.text('Other synthetic screen'), findsOneWidget);
    expect(find.byType(HaleySensorsScreen, skipOffstage: false), findsOneWidget);
    nav.pop();
    await t.pumpAndSettle();
    await other;
    check.resume.complete(null);
    await t.pumpAndSettle();
    expect(opened, isNot(contains('whole-record fixture writer')));

    await chooseErase();
    expect(opened.where((e) => e == 'whole-record fixture writer'), hasLength(1));
  });

  testWidgets('Permissions opens Sensors before any whole-record erase', (t) async {
    final oldOwner = HaleyOwnerCheck.instance;
    final check = _DelayedRecordCheck()..resume.complete(null);
    HaleyOwnerCheck.instance = check;
    addTearDown(() => HaleyOwnerCheck.instance = oldOwner);

    await tall(t, const Scaffold(body: HaleySensorRecordTile()));
    await t.tap(find.text('Sensor record'));
    await t.pumpAndSettle();
    // Match the old direct destructive action as well as its replacement.
    final entry = find.textContaining(RegExp(r'Open Sensors|Delete the sensor record'));
    expect(entry, findsOneWidget);
    await t.tap(entry);
    await t.pumpAndSettle();
    expect(opened, isNot(contains('whole-record fixture writer')));
    expect(check.entered.isCompleted, isFalse);
    expect(find.byType(HaleySensorsScreen), findsOneWidget);

    final review = find.text('Delete the whole record');
    await t.scrollUntilVisible(review, 700, scrollable: find.byType(Scrollable).first);
    await t.tap(review);
    await t.pumpAndSettle();
    expect(find.text('Delete the whole sensor record?'), findsOneWidget);
    expect(opened, isNot(contains('whole-record fixture writer')));
    await t.tap(find.text('Keep it'));
    await t.pumpAndSettle();
    expect(check.entered.isCompleted, isFalse);

    await t.tap(review);
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(check.entered.isCompleted, isTrue);
    expect(opened.where((reading) => reading == 'whole-record fixture writer'), hasLength(1));

    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Open Sensors to manage history'), findsNothing);
    expect(find.textContaining('9 days recorded'), findsNothing);
  });

  for (final returnBeforeResult in [false, true]) {
    testWidgets('a covered sensor cannot erase after a delayed owner check '
        '(returned: $returnBeforeResult)', (t) async {
      final oldOwner = HaleyOwnerCheck.instance;
      final check = _DelayedRecordCheck();
      HaleyOwnerCheck.instance = check;
      addTearDown(() => HaleyOwnerCheck.instance = oldOwner);

      await tall(t, SensorPage(SensorCatalog.of('light_lux')!, desk: desk()));
      Future<void> chooseErase() async {
        await t.tap(find.text('Restart this sensor'));
        await t.pumpAndSettle();
        await t.tap(find.text('Restart and erase history'));
        await t.pumpAndSettle();
      }

      await chooseErase();
      expect(check.entered.isCompleted, isTrue);
      final nav = Navigator.of(t.element(find.byType(SensorPage)));
      final other = nav.push<void>(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other synthetic screen')),
      ));
      await t.pumpAndSettle();
      expect(find.text('Other synthetic screen'), findsOneWidget);
      expect(find.byType(SensorPage, skipOffstage: false), findsOneWidget,
          reason: 'the previous sensor stays mounted underneath');
      if (returnBeforeResult) {
        nav.pop();
        await t.pumpAndSettle();
        await other;
      }
      check.resume.complete(null);
      await t.pumpAndSettle();
      List<Map> attempts() =>
          opened.whereType<Map>().where((m) => m['erase'] == true).toList();
      expect(attempts(), isEmpty, reason: 'a departed review must not reach the real erase path');
      if (!returnBeforeResult) {
        nav.pop();
        await t.pumpAndSettle();
        await other;
      }

      await chooseErase();
      expect(attempts().single, {'key': 'light_lux', 'source': '', 'erase': true});
    });
  }

  testWidgets('an erase on another engine refreshes only affected open charts', (t) async {
    final across = StreamController<String>.broadcast();
    var erased = false;
    var fetched = 0;
    final views = <SensorView>[];
    final d = SensorDesk(erasedStreams: across.stream, fetch: (keys, from, to, width) async {
      fetched++;
      return {'light_lux': [if (!erased) SensorBin(from, n: 1, mean: 123)]};
    });
    await tall(t, Scaffold(body: SensorChartView(const SensorQuery(['light_lux']), desk: d, onView: views.add)));
    expect(views.last.empty, isFalse);
    final baseline = fetched;
    across.add('steps_total');
    await t.pumpAndSettle();
    expect(fetched, baseline);
    erased = true;
    across.add('light_lux');
    await t.pumpAndSettle();
    expect(fetched, baseline + 1);
    expect(views.last.empty, isTrue);
    await t.pumpWidget(const SizedBox.shrink());
    await across.close();
  });

  testWidgets('native reset messages clear gauges and zero only the reset counter', (t) async {
    final events = StreamController<Object?>.broadcast();
    final l = SensorLive(open: (_) => events.stream);
    final light = l.watch('light_lux'), battery = l.watch('battery_pct'), step = l.watch('steps_total');
    await t.pump();
    events.add({'k': 'light_lux', 'v': [500.0]});
    events.add({'k': 'battery_pct', 'v': [81.0]});
    events.add({'k': 'steps_total', 'v': [3191.0]});
    await t.pump();
    expect(light.value?.values, [500.0]);
    expect(step.value?.values, [3191.0]);
    events.add({'k': 'light_lux', 'reset': true, 'zero': false});
    events.add({'k': 'steps_total', 'reset': true, 'zero': true});
    await t.pump();
    expect(light.value, isNull);
    expect(step.value?.values, [0]);
    expect(battery.value?.values, [81.0]);
    events.add({'k': 'light_lux', 'v': [500.0]}); // a genuine new sample can be unchanged
    events.add({'k': 'steps_total', 'v': [3.0]});
    await t.pump();
    expect(light.value?.values, [500.0]);
    expect(step.value?.values, [3.0]);
    l.release('light_lux'); l.release('battery_pct'); l.release('steps_total');
    await t.pump();
    await events.close();
  });

  testWidgets('an open chart discards erased readings and unrelated erasure leaves it alone', (t) async {
    var erased = false;
    var reads = 0;
    final d = SensorDesk(fetch: (keys, from, to, width) async {
      reads++;
      return {'light_lux': [if (!erased) SensorBin(from, n: 1, mean: 123)]};
    });
    final views = <SensorView>[];
    await tall(t, Scaffold(body: SensorChartView(const SensorQuery(['light_lux']), desk: d, onView: views.add)));
    expect(views.last.empty, isFalse);
    final before = reads;
    await d.afterSensorErasure('room_c');
    await t.pumpAndSettle();
    expect(reads, before);
    erased = true;
    await d.afterSensorErasure('light_lux');
    await t.pumpAndSettle();
    expect(views.last.empty, isTrue);
  });

  testWidgets('narrow history, restart choice and CSV range fit', (t) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: SensorPage(SensorCatalog.of('light_lux')!, desk: desk())));
    await t.pumpAndSettle();
    for (final title in ['Restart this sensor', 'Export CSV']) {
      await t.ensureVisible(find.text(title));
      await t.pumpAndSettle();
      await t.tap(find.text(title));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      Navigator.of(t.element(find.text(title).first)).pop();
      await t.pumpAndSettle();
    }
  });

  for (final entry in SensorCatalog.entries.where((e) => e.shown)) {
    testWidgets('narrow ${entry.key} keep, date export and targeted erase', (t) async {
      t.view.physicalSize = const Size(320, 3000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final now = DateTime(2026, 12, 16, 14, 23);
      final reads = <(List<String>, DateTime, DateTime)>[];
      final saved = <String>[];
      final d = SensorDesk(clock: () => now, fetch: (keys, from, to, width) async {
        reads.add((keys, from, to));
        return {
          entry.key: [SensorBin(from, n: 1, mean: 123, inc: 12, min: 123, max: 123, direction: 123, last: 123, sum: 123)],
          'unrelated': [SensorBin(from, n: 1, mean: 7894)],
        };
      }, saveTable: (csv, about) async {
        saved.add(csv);
        return 'Readings.csv';
      });
      await t.pumpWidget(MaterialApp(home: SensorPage(entry, desk: d)));
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        await t.tap(find.text(label).last);
        await t.pumpAndSettle();
      }
      final restart = entry.key == 'steps_total' ? 'Reset step counter' : 'Restart this sensor';
      await tap(restart);
      await tap('Restart and keep history');
      await tap('7 days');
      await tap('Export CSV');
      expect(find.text('Last 7 days'), findsOneWidget);
      reads.clear();
      await tap('Save CSV');
      expect(reads.single.$1, [entry.key]);
      expect(reads.single.$2, DateTime(2026, 12, 9, 14, 23));
      expect(reads.single.$3, now);
      expect(saved.single, isNot(contains('7894')));
      await tap(restart);
      await tap('Restart and erase history');
      expect(opened.whereType<Map>().where((m) => m['erase'] != null), [
        for (final erase in [false, true]) {'key': entry.key, 'source': '', 'erase': erase},
      ]);
    });
  }

  testWidgets('the hub: live readings, what is missing, findings, what uses sensors', (t) async {
    await tall(t, HaleySensorsScreen(desk: desk()));
    expect(find.text('321 lx'), findsOneWidget);
    expect(find.text('Not on this phone: room temperature.'), findsOneWidget);
    expect(find.text('Light goes with battery temperature.'), findsOneWidget);
    for (final s in ['Planes and satellites overhead', 'Air gestures', 'Wi-Fi network check', 'Charging readout', 'Make a chart', '1 more sensors']) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    // "Don't tell me again" takes it away.
    await t.tap(find.text('Light goes with battery temperature.'));
    await t.pumpAndSettle();
    await t.tap(find.text("Don't tell me again"));
    await t.pumpAndSettle();
    expect(find.text('Light goes with battery temperature.'), findsNothing);
  });

  for (final (key, button, method) in [
    ('health_steps', 'Import steps', 'importSteps'),
    ('uwb_ready', 'Allow UWB checks', 'allowUwb'),
  ]) {
    testWidgets('only a tap asks the service for $key', (t) async {
      await tall(t, SensorPage(SensorCatalog.of(key)!, desk: desk()));
      expect(opened, isNot(contains(method)));
      await t.tap(find.text(button));
      await t.pumpAndSettle();
      expect(opened.where((v) => v == method), hasLength(1));
      expect(find.text('Test service response'), findsOneWidget);
    });
  }

  testWidgets('the Steps reset label refreshes the live count without deleting history', (t) async {
    await tall(t, SensorPage(SensorCatalog.of('steps_total')!, desk: desk()));
    expect(find.text('4321'), findsOneWidget);
    await t.tap(find.text('Reset step counter'));
    await t.pumpAndSettle();
    expect(opened.whereType<Map>().where((m) => m['erase'] != null), isEmpty);
    await t.tap(find.text('Restart and keep history'));
    await t.pumpAndSettle();
    expect(opened.whereType<Map>().where((m) => m['key'] == 'steps_total').single, containsPair('erase', false));
    expect(find.text('Step counter reset to zero. Recorded history is unchanged.'), findsOneWidget);
    expect(find.text('Live counter, separate from History'), findsOneWidget);
    expect(find.text('4321'), findsNothing);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    await tall(t, SensorPage(SensorCatalog.of('health_steps')!, desk: desk()));
    expect(find.text('Reset step counter'), findsNothing);
    expect(find.text('Restart this sensor'), findsOneWidget);
  });

  testWidgets('the Light page can cancel or erase only the selected sensor', (t) async {
    await tall(t, SensorPage(SensorCatalog.of('light_lux')!, desk: desk()));
    await t.tap(find.text('Restart this sensor'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(opened.whereType<Map>().where((m) => m['erase'] != null), isEmpty);
    await t.tap(find.text('Restart this sensor'));
    await t.pumpAndSettle();
    await t.tap(find.text('Restart and erase history'));
    await t.pumpAndSettle();
    expect(opened.whereType<Map>().where((m) => m['erase'] != null).single,
        {'key': 'light_lux', 'source': '', 'erase': true});
  });

  testWidgets('History exports only this sensor and starts with the visible date range', (t) async {
    final now = DateTime(2026, 12, 16, 14, 23);
    final reads = <(List<String>, DateTime, DateTime)>[];
    final saves = <String>[];
    final d = SensorDesk(clock: () => now, fetch: (keys, from, to, width) async {
      reads.add((keys, from, to));
      return {
        'light_lux': [SensorBin(from, n: 1, mean: 123)],
        'battery_c': [SensorBin(from, n: 1, mean: 7894)],
      };
    }, saveTable: (csv, about) async {
      saves.add(csv);
      return 'Light.csv';
    });
    await tall(t, SensorPage(SensorCatalog.of('light_lux')!, desk: d));
    await t.tap(find.text('7 days'));
    await t.pumpAndSettle();
    await t.tap(find.text('Export CSV'));
    await t.pumpAndSettle();
    expect(find.text('Last 7 days'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(saves, isEmpty);
    reads.clear();
    await t.tap(find.text('Export CSV'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save CSV'));
    await t.pumpAndSettle();
    expect(reads.single.$1, ['light_lux']);
    expect(reads.single.$2, DateTime(2026, 12, 9, 14, 23));
    expect(reads.single.$3, now);
    expect(saves.single, startsWith('Time (local),Light (lx)\n'));
    expect(saves.single, contains(',123'));
    expect(saves.single, isNot(contains('7894')));
    expect(find.textContaining('in Documents'), findsOneWidget);
  });

  testWidgets('leaving during Bluetooth export setup cancels the old range dialog', (t) async {
    final source = Completer<String>();
    var calls = 0;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('haley/sensor_record'), (c) async {
      if (c.method == 'selectedSensor') {
        calls++;
        return calls == 1 ? source.future : 'synthetic-selected';
      }
      return null;
    });
    final d = SensorDesk(fetch: (keys, from, to, width) async => {
      'gatt_bpm': [SensorBin(from, n: 1, mean: 7.2)],
    });
    await tall(t, SensorPage(SensorCatalog.of('gatt_bpm')!, desk: d));
    await t.tap(find.text('Export CSV'));
    await t.pump();
    expect(calls, 1);
    final nav = Navigator.of(t.element(find.byType(SensorPage)));
    unawaited(nav.push<void>(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Other synthetic screen')),
    )));
    await t.pumpAndSettle();
    nav.pop();
    await t.pumpAndSettle();
    source.complete('synthetic-selected');
    await t.pumpAndSettle();
    expect(find.text('Save CSV'), findsNothing);
    await t.tap(find.text('Export CSV'));
    await t.pumpAndSettle();
    expect(find.text('Save CSV'), findsOneWidget);
  });

  for (final departure in ['route', 'background']) {
    testWidgets('pending sensor export stops across $departure', (t) async {
      final result = Completer<Map<String, List<SensorBin>>>();
      var holdRead = false;
      var requested = false;
      var writes = 0;
      final d = SensorDesk(fetch: (keys, from, to, width) async {
        if (holdRead) {
          requested = true;
          return result.future;
        }
        return {'light_lux': [SensorBin(from, n: 1, mean: 123)]};
      }, saveTable: (csv, title) async { writes++; return 'Light.csv'; });
      await tall(t, SensorPage(SensorCatalog.of('light_lux')!, desk: d));
      await t.tap(find.text('Export CSV'));
      await t.pumpAndSettle();
      holdRead = true;
      await t.tap(find.text('Save CSV'));
      await t.pumpAndSettle();
      expect(requested, isTrue);
      if (departure == 'background') {
        backgroundAndReturn(t);
        await t.pumpAndSettle();
      } else {
        final nav = Navigator.of(t.element(find.byType(SensorPage)));
        unawaited(nav.push<void>(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Other synthetic screen')),
        )));
        await t.pumpAndSettle();
        nav.pop();
        await t.pumpAndSettle();
      }
      holdRead = false;
      result.complete({'light_lux': [SensorBin(DateTime.now(), n: 1, mean: 123)]});
      await t.pumpAndSettle();
      expect(writes, 0);
      await t.tap(find.text('Export CSV'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save CSV'));
      await t.pumpAndSettle();
      expect(writes, 1);
    });
  }

  testWidgets('the custom date picker includes the last selected local day', (t) async {
    final now = DateTime(2026, 12, 16, 14, 23);
    final ranges = <(DateTime, DateTime)>[];
    final d = SensorDesk(clock: () => now, fetch: (keys, from, to, width) async {
      ranges.add((from, to));
      return {'light_lux': [SensorBin(from, n: 1, mean: 123)]};
    }, saveTable: (csv, about) async => 'Light.csv');
    await tall(t, SensorPage(SensorCatalog.of('light_lux')!, desk: d));
    await t.tap(find.text('Export CSV'));
    await t.pumpAndSettle();
    await t.tap(find.text('Today').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Custom dates…').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Choose dates'));
    await t.pumpAndSettle();
    final semantics = t.ensureSemantics();

    t.view.physicalSize = const Size(360, 820);
    await t.pumpAndSettle();
    final picker = find.byType(DateRangePickerDialog);
    await t.tap(find.bySemanticsLabel(RegExp(r'December 10, 2026')).hitTestable().first);
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel(RegExp(r'December 12, 2026')).hitTestable().first);
    await t.pumpAndSettle();
    ranges.clear();
    await t.tap(find.descendant(of: picker, matching: find.text('Save')));
    await t.pumpAndSettle();
    semantics.dispose();
    expect(ranges.single, (DateTime(2026, 12, 10), DateTime(2026, 12, 13)));
  });

  test('an erase during history lookup cancels only affected exports before writing', () async {
    for (final erased in ['light_lux', 'battery_c', SensorDesk.allHistory]) {
      final erases = StreamController<String>.broadcast(sync: true);
      final lookup = Completer<Map<String, List<SensorBin>>>();
      final now = DateTime(2026, 12, 16, 14);
      var writes = 0;
      final desk = SensorDesk(clock: () => now, erasedStreams: erases.stream,
        fetch: (_, _, _, _) => lookup.future,
        saveTable: (csv, label) async { writes++; return 'Light.csv'; });
      const query = SensorQuery(['light_lux']);
      final work = desk.saveCsv(query, dates: (from: now.subtract(const Duration(days: 1)), to: now));
      erases.add(erased);
      lookup.complete({'light_lux': [SensorBin(now.subtract(const Duration(hours: 1)), n: 1, mean: 123)]});
      final note = await work;
      if (erased != 'battery_c') {
        expect(note, contains('history changed'));
        expect(writes, 0);
      } else {
        expect(note, contains('Light.csv'));
        expect(writes, 1);
      }
      await erases.close();
      desk.dispose();
    }
  });

  test('empty and unsuccessful exports are different and neither retries saving', () async {
    final dates = (from: DateTime(2026, 12, 9), to: DateTime(2026, 12, 11));
    const q = SensorQuery(['light_lux']);
    var saves = 0;
    final d = SensorDesk(fetch: (keys, from, to, width) async => {},
        saveTable: (csv, about) async { saves++; return null; });
    expect(await d.saveCsv(q, dates: dates), 'No readings in that date range.');
    expect(saves, 0);
    final failed = SensorDesk(fetch: (keys, from, to, width) async =>
      {'light_lux': [SensorBin(from, n: 1, mean: 123)]},
      saveTable: (csv, about) async { saves++; return null; });
    expect(await failed.saveCsv(q, dates: dates), 'Could not export the readings. Try again.');
    expect(saves, 1);
  });

  testWidgets('a date export cannot silently switch to a different paired device', (t) async {
    var source = 'fixture-A';
    final outputs = <String>[];
    final now = DateTime(2026, 12, 16, 14);
    final d = SensorDesk(clock: () => now, fetch: (keys, from, to, width) async =>
      {'gatt_bpm': [SensorBin(from, n: 1, mean: source == 'fixture-A' ? 72.0 : 146.0)]},
      saveTable: (csv, label) async { outputs.add(csv); return 'Heart.csv'; });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('haley/sensor_record'), (c) async => c.method == 'selectedSensor' ? source : null);
    await tall(t, SensorPage(SensorCatalog.of('gatt_bpm')!, desk: d));
    await t.tap(find.text('Export CSV'));
    await t.pumpAndSettle();
    expect(find.text('Save CSV'), findsOneWidget);
    source = 'fixture-B';
    await t.tap(find.text('Save CSV'));
    await t.pumpAndSettle();
    expect(outputs, isEmpty, reason: 'no data from the unreviewed Bluetooth source may be saved');
    expect(find.textContaining('selected Bluetooth sensor changed'), findsOneWidget);
    await t.tap(find.text('Export CSV'));
    await t.pumpAndSettle();
    await t.tap(find.text('Save CSV'));
    await t.pumpAndSettle();
    expect(outputs.single, contains(',146'), reason: 'a fresh export from B is allowed');
    expect(outputs.single, isNot(contains('fixture-B')));
  });

  test('a combined sensor CSV cannot switch its Bluetooth sources during the read', () async {
    final start = Completer<void>();
    final data = Completer<Map<String, List<SensorBin>>>();
    final source = {'gatt_bpm': 'first-fixture', 'gatt_body_c': 'filter-fixture'};
    var writes = 0;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('haley/sensor_record'), (c) async {
      if (c.method == 'selectedSensor') return source[(c.arguments as Map)['key']];
      return null;
    });
    final desk = SensorDesk(clock: () => DateTime(2026, 12, 16, 14),
      fetch: (keys, from, to, width) async {
        expect(keys.toSet(), {'gatt_bpm', 'gatt_body_c', 'light_lux'});
        start.complete();
        return data.future;
      }, saveTable: (_, __) async { writes++; return 'Combined.csv'; });
    addTearDown(desk.dispose);
    const q = SensorQuery(['gatt_bpm', 'light_lux'],
        filters: [SensorFilter(key: 'gatt_body_c', over: 10, said: 'synthetic filter')]);
    final pending = desk.saveCsv(q);
    await start.future;
    source['gatt_bpm'] = 'switched-fixture';
    final at = DateTime(2026, 12, 16, 10);
    data.complete({
      'gatt_bpm': [SensorBin(at, n: 2, mean: 17)],
      'gatt_body_c': [SensorBin(at, n: 2, mean: 11)],
      'light_lux': [SensorBin(at, n: 2, mean: 3)],
    });
    expect(await pending, SensorDesk.exportSourceChanged);
    expect(writes, 0);
  });

  test('combined native exports bind every selected or filtered Bluetooth stream', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <Map>[];
    messenger.setMockMethodCallHandler(const MethodChannel('haley/sensor_record'), (c) async {
      if (c.method == 'selectedSensor') {
        return (c.arguments as Map)['key'] == 'gatt_bpm' ? 'fixture-bound' : 'fixture-filter';
      }
      if (c.method == 'buckets') {
        final a = c.arguments as Map;
        calls.add(a);
        return {
          for (final key in (a['streams'] as List).cast<String>())
            key: [{'start': a['from'], 'n': 2, 'mean': 22}],
        };
      }
      return null;
    });
    const q = SensorQuery(['gatt_bpm', 'light_lux'],
        filters: [SensorFilter(key: 'gatt_body_c', over: 10, said: 'synthetic filter')], against: true);
    final outputs = <String>[];
    final desk = SensorDesk(clock: () => DateTime(2026, 12, 16, 14),
        erasedStreams: const Stream<String>.empty(),
        saveTable: (csv, _) async { outputs.add(csv); return 'Combined.csv'; });
    addTearDown(desk.dispose);
    expect(await desk.saveCsv(q), contains('Saved as'));
    expect(calls, hasLength(2));
    for (final call in calls) {
      expect(call['expectedSources'], {'gatt_bpm': 'fixture-bound', 'gatt_body_c': 'fixture-filter'});
    }
    expect(outputs.single, isNot(contains('fixture-')));
    expect(outputs.single.split('\n').first, contains('Light'));
  });

  test('the exact native date query carries its source and a late selection change is not saved', () async {
    final from = DateTime(2026, 12, 16), to = DateTime(2026, 12, 16, 1);
    var current = 'fixture-A', writes = 0;
    final asked = Completer<Map>();
    final data = Completer<Map<String, Object?>>();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('haley/sensor_record'), (c) async {
      if (c.method == 'selectedSensor') return current;
      if (c.method == 'buckets') {
        asked.complete(c.arguments as Map);
        return data.future;
      }
      return null;
    });
    final d = SensorDesk(erasedStreams: const Stream<String>.empty(),
        saveTable: (csv, label) async { writes++; return 'Heart.csv'; });
    addTearDown(d.dispose);
    final pending = d.saveCsv(const SensorQuery(['gatt_bpm']), dates: (from: from, to: to), expectedSource: 'fixture-A');
    final query = await asked.future.timeout(const Duration(seconds: 2));
    expect(query, containsPair('exact', true));
    expect(query, containsPair('expectedSource', 'fixture-A'));
    expect(query, containsPair('streams', ['gatt_bpm']));
    current = 'fixture-B';
    data.complete({'gatt_bpm': [
      {'start': from.millisecondsSinceEpoch, 'n': 1, 'mean': 72.0},
    ]});
    expect(await pending, SensorDesk.exportSourceChanged);
    expect(writes, 0);
  });

  testWidgets('restarting pressure clears its transient marked height but does not erase history', (t) async {
    SensorLive.instance = SensorLive(open: (_) => Stream.fromIterable([
      {'k': 'pressure_hpa', 'v': [1011.0], 'a': 3},
    ]));
    await tall(t, SensorPage(SensorCatalog.of('pressure_hpa')!, desk: desk()));
    final mark = find.text('Mark this height');
    await t.tap(mark);
    await t.pumpAndSettle();
    expect(find.textContaining('Marked at 1011'), findsOneWidget);
    await t.tap(find.text('Restart this sensor'));
    await t.pumpAndSettle();
    await t.tap(find.text('Restart and keep history'));
    await t.pumpAndSettle();
    expect(opened, contains(containsPair('erase', false)));
    expect(mark, findsOneWidget);
    expect(find.textContaining('Marked at 1011'), findsNothing);
  });

  testWidgets('an external reset expires only the selected sensor’s live tool reference', (t) async {
    final resets = StreamController<SensorResetEvent>.broadcast(sync: true);
    addTearDown(resets.close);
    SensorLive.instance = SensorLive(resetEvents: resets.stream, open: (_) => Stream.fromIterable([
      {'k': 'pressure_hpa', 'v': [1012.0], 'a': 3},
    ]));
    await tall(t, SensorPage(SensorCatalog.of('pressure_hpa')!, desk: desk()));
    await t.tap(find.text('Mark this height'));
    await t.pumpAndSettle();
    expect(find.textContaining('Marked at 1012'), findsOneWidget);

    resets.add((key: 'light_lux', erased: true));
    await t.pumpAndSettle();
    expect(find.textContaining('Marked at 1012'), findsOneWidget);

    resets.add((key: 'pressure_hpa', erased: false));
    await t.pumpAndSettle();
    expect(find.text('Mark this height'), findsOneWidget);
    expect(find.textContaining('Marked at 1012'), findsNothing);
  });

  testWidgets('a late Bluetooth device list cannot reopen a departed selection', (t) async {
    final devices = Completer<Map<String, String>>();
    final writes = <Map>[];
    var reads = 0;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('haley/sensor_record'), (c) async {
        return switch (c.method) {
          'needsSensorConnect' => false,
          'selectedSensor' => 'test-previous',
          'pairedSensors' => (++reads == 1 ? await devices.future : {'test-next': 'Synthetic fixture'}),
          'chooseSensor' => writes.isEmpty ? (writes..add(c.arguments as Map)).isNotEmpty : false,
          _ => null,
        };
    });
    await tall(t, SensorPage(SensorCatalog.of('gatt_bpm')!, desk: desk()));
    await t.tap(find.text('Choose paired sensor'));
    await t.pumpAndSettle();
    expect(reads, 1);
    final nav = Navigator.of(t.element(find.byType(SensorPage)));
    unawaited(nav.push<void>(MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('Other synthetic screen')),
    )));
    await t.pumpAndSettle();
    nav.pop();
    await t.pumpAndSettle();
    devices.complete({'test-next': 'Synthetic fixture'});
    await t.pumpAndSettle();
    expect(find.text('Paired sensors'), findsNothing);
    expect(writes, isEmpty);
    await t.tap(find.text('Choose paired sensor'));
    await t.pumpAndSettle();
    await t.tap(find.text('Synthetic fixture'));
    await t.pumpAndSettle();
    expect(writes.single, {'key': 'gatt_bpm', 'address': 'test-next', 'expected': 'test-previous'});
  });

  testWidgets('paired heart sensor selection goes to the existing native port', (t) async {
    await tall(t, SensorPage(SensorCatalog.of('gatt_bpm')!, desk: desk()));
    await t.tap(find.text('Choose paired sensor'));
    await t.pumpAndSettle();
    await t.tap(find.text('Test strap'));
    await t.pumpAndSettle();
    expect(opened.last, {'key': 'gatt_bpm', 'address': 'test-address', 'expected': ''});
    expect(find.textContaining('Selected Test strap'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(opened.last, {'key': 'gatt_bpm', 'address': '', 'expected': 'test-address'});
    expect(find.text('Selection restored'), findsOneWidget);
  });

  testWidgets('a sensor page shows it live, charts it, and sets an alert', (t) async {
    final d = desk();
    await tall(t, SensorPage(SensorCatalog.of('light_lux')!, desk: d, part: const {'name': 'TMD2755 light', 'maker': 'ams', 'range': 60000.0, 'step': 0.01, 'powerMa': 0.2}));
    expect(find.text('321 lx'), findsOneWidget);
    expect((opened.last as Map)['fast'], isTrue);
    await t.tap(find.text('7 days'));
    await t.pumpAndSettle();
    expect(find.textContaining('Light: '), findsWidgets);
    await t.tap(find.text('Add an alert'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '500');
    await t.pumpAndSettle();
    await t.tap(find.text('Set'));
    await t.pumpAndSettle();
    expect(alerts.single, allOf(containsPair('key', 'light_lux'), containsPair('over', 500.0)));
    expect(find.text('Light over 500 lx'), findsOneWidget);
  });


  for (final departure in ['stay', 'route', 'background']) {
    testWidgets('combined chart export stays single and on its reviewed page (departure: $departure)', (t) async {
      var hold = false;
      var pendingReads = 0;
      final release = Completer<Map<String, List<SensorBin>>>();
      final csvs = <String>[];
      Map<String, List<SensorBin>> data(DateTime from) => {
        'light_lux': [SensorBin(from, n: 1, mean: 27)],
        'battery_c': [SensorBin(from, n: 1, mean: 72)],
      };
      final d = SensorDesk(clock: () => DateTime(2026, 12, 16, 14), fetch: (keys, from, to, width) async {
        if (hold) {
          pendingReads++;
          return release.future;
        }
        return data(from);
      }, saveTable: (csv, label) async { csvs.add(csv); return 'Chart.csv'; });
      const q = SensorQuery(['light_lux', 'battery_c']);
      await tall(t, SensorChartScreen(desk: d, query: q));
      final save = find.byTooltip('Save as a spreadsheet');
      hold = true;
      await t.tap(save);
      await t.pumpAndSettle();
      expect(pendingReads, 1);
      if (departure == 'background') {
        backgroundAndReturn(t);
        await t.pumpAndSettle();
      } else if (departure == 'route') {
        final nav = Navigator.of(t.element(find.byType(SensorChartScreen)));
        unawaited(nav.push<void>(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Different synthetic screen')),
        )));
        await t.pumpAndSettle();
        nav.pop();
        await t.pumpAndSettle();
      } else {
        await t.tap(save);
        await t.pumpAndSettle();
      }
      hold = false;
      release.complete(data(DateTime(2026, 12, 16)));
      await t.pumpAndSettle();
      expect(csvs, hasLength(departure == 'stay' ? 1 : 0));
      await t.tap(save);
      await t.pumpAndSettle();
      expect(csvs, hasLength(departure == 'stay' ? 2 : 1));
      expect(csvs.last.split('\n').first, contains('Light'));
      expect(csvs.last.split('\n').first, contains('Battery temperature'));
    });
  }

  testWidgets('the chart maker changes the question, and follows a change made by voice', (t) async {
    final d = desk();
    await tall(t, SensorChartScreen(desk: d, query: const SensorQuery(['light_lux'], times: SensorTimes.week)));
    await t.tap(find.text('Only: all times'));
    await t.pumpAndSettle();
    await t.tap(find.text('at night').last);
    await t.pumpAndSettle();
    expect(d.live!.filters.single.fromHour, 22);
    await t.runAsync(() => d.answer('add battery temperature'));
    await t.pumpAndSettle();
    expect(find.text('Battery temperature'), findsOneWidget);
  });
}
