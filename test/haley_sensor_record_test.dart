import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_catalog.dart';
import 'package:private_agent/services/haley_sensor_record.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_document_tools.dart' show HaleyDocumentTools;
import 'package:private_agent/services/haley_owner_check.dart';
import 'package:private_agent/services/haley_table_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedOwnerCheck extends HaleyOwnerCheck {
  _DelayedOwnerCheck(this.entered, this.resume);
  final Completer<void> entered;
  final Completer<String?> resume;

  @override
  Future<String?> stops(String what) {
    entered.complete();
    return resume.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('voice reset shares the one step-counter action and never erases the record', () async {
    const sensorChannel = MethodChannel('haley/sensor_record');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    var ok = true;
    messenger.setMockMethodCallHandler(sensorChannel, (method) async {
      if (method.method == 'blob') return null; // existing lazy named-places read
      calls.add(method.method);
      return ok ? 'restarted' : 'no_baseline';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(sensorChannel, null));
    final record = HaleySensorRecord();
    expect(record.wants('Reset my step counter!'), isTrue);
    expect(record.wants('Reset all my sensors'), isFalse);
    expect(record.wants('Reset the Health Connect step counter'), isFalse);
    expect((await record.answer('Reset my step counter!'))?.spoken, contains('Recorded history is unchanged.'));
    ok = false;
    expect((await record.answer('Zero my step count'))?.spoken, startsWith('Could not reset'));
    expect(calls, ['restartSensorReading', 'restartSensorReading']);
  });

  test('sensor restart chooses an exact stream; erase waits for fresh yes', () async {
    const channel = MethodChannel('haley/sensor_record');
    final calls = <Map>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (method) async {
      if (method.method != 'restartSensorReading') return null;
      final args = method.arguments as Map;
      calls.add(args);
      return args['erase'] == true ? 'erased' : 'restarted';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final record = HaleySensorRecord();
    for (final entry in SensorCatalog.entries) {
      expect(record.wants('restart ${entry.label} and erase its history'), isTrue, reason: entry.key);
    }
    expect(record.wants('restart all sensors and erase history'), isFalse);
    expect(record.wants('restart light and air pressure and erase history'), isFalse);
    final preserved = await record.answer('restart light and keep its history');
    expect(preserved?.spoken, contains('Recorded history is unchanged'));
    expect(calls.single, {'key': 'light_lux', 'source': '', 'erase': false});
    expect((await record.answer('restart air pressure and erase its history'))?.spoken,
        contains('permanently erase'));
    expect(calls, hasLength(1));
    expect((await record.answer("yes, don't ask again"))?.spoken, 'Nothing was erased.');
    expect(calls, hasLength(1));
    await record.answer('restart air pressure and erase its history');
    expect((await record.answer('yes'))?.spoken, contains('erased its saved readings'));
    expect(calls.last, {'key': 'pressure_hpa', 'source': '', 'erase': true});
  });

  test('selective erase cannot turn an always response or a later unrelated yes into deletion', () async {
    const channel = MethodChannel('haley/sensor_record');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <Map>[];
    final questions = HaleyQuestions.instance;
    questions.clear();
    messenger.setMockMethodCallHandler(channel, (method) async {
      if (method.method != 'restartSensorReading') return null;
      calls.add(method.arguments as Map);
      return 'erased';
    });
    addTearDown(() {
      questions.clear();
      messenger.setMockMethodCallHandler(channel, null);
    });
    final sensor = HaleySensorRecord();
    const ask = 'restart light and erase its history';
    await sensor.answer(ask);
    const reusable = "yes, don't ask again";
    final normalized = await questions.heard(reusable);
    final denied = await sensor.answer(normalized);
    expect(denied?.spoken, 'Nothing was erased.');
    expect(calls, isEmpty);

    await sensor.answer(ask);
    expect(await questions.heard('what is the weather'), 'what is the weather');
    expect(questions.current, isNull);
    expect(sensor.wants('yes'), isFalse);
    expect(calls, isEmpty);

    await sensor.answer(ask);
    expect((await sensor.answer(await questions.heard('yes')))?.spoken, contains('erased its saved readings'));
    expect(calls.single, {'key': 'light_lux', 'source': '', 'erase': true});
  });

  test('a queue cannot arm an erase and a cancelled Android check never reaches the writer', () async {
    const channel = MethodChannel('haley/sensor_record');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final nativeWrites = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'restartSensorReading') return null;
      nativeWrites.add(call.arguments as Map);
      return 'erased';
    });
    final ownerCheck = HaleyOwnerCheck.instance;
    final entered = Completer<void>();
    final resume = Completer<String?>();
    HaleyOwnerCheck.instance = _DelayedOwnerCheck(entered, resume);
    addTearDown(() {
      HaleyOwnerCheck.instance = ownerCheck;
      HaleyQuestions.instance.clear();
      messenger.setMockMethodCallHandler(channel, null);
    });
    final sensor = HaleySensorRecord();
    const ask = 'restart air pressure and erase its history';
    final queued = await runZoned(() => sensor.answer(ask),
        zoneValues: {HaleyDocumentTools.turnKey: Object()});
    expect(queued?.spoken, contains('Ask separately'));
    expect(sensor.wants('yes'), isFalse);
    await sensor.answer(ask);
    var active = true;
    final confirming = sensor.answer('yes', stillActive: () => active);
    await entered.future;
    active = false;
    resume.complete(null);
    expect((await confirming)?.spoken, 'Nothing was erased.');
    expect(nativeWrites, isEmpty);
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));
  final now = DateTime(2026, 12, 11, 18, 0);

  test('spoken export cannot write a result fetched before a matching erase', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final pending = Completer<List<Map<String, Object?>>>();
    final fetched = Completer<void>();
    var writes = 0;
    final desk = SensorDesk(erasedStreams: erases.stream);
    final r = HaleySensorRecord(desk: desk, clock: () => now,
        status: () async => {'environment': true},
        query: (_, _) { fetched.complete(); return pending.future; },
        saveTable: (csv, title) async { writes++; return 'old.csv'; });
    final export = r.answer('export the sensor record to a csv');
    await fetched.future;
    erases.add('light_lux');
    pending.complete([{'t': now.millisecondsSinceEpoch, 'light_lux': 123}]);
    expect((await export)?.spoken, contains('history changed'));
    expect(writes, 0);
    await erases.close();
    desk.dispose();
  });

  test('spoken export cannot save after its request becomes inactive', () async {
    final pending = Completer<List<Map<String, Object?>>>();
    final fetched = Completer<void>();
    var active = true, writes = 0;
    final r = HaleySensorRecord(clock: () => now, status: () async => {'environment': true},
        query: (_, _) { fetched.complete(); return pending.future; },
        saveTable: (_, _) async { writes++; return 'unwanted.csv'; });
    final request = r.answer('export the sensor record to a csv', stillActive: () => active);
    await fetched.future;
    active = false;
    pending.complete([{'t': now.millisecondsSinceEpoch, 'light_lux': 123}]);
    expect((await request)?.spoken, contains('request ended'));
    expect(writes, 0);
  });

  test('record CSV preserves place names as cells, and counts only exported readings', () async {
    final names = ['North, "Quiet" Lab', '=Literal place'];
    final places = jsonEncode([
      {'name': names.first, 'lat': 45, 'lon': -78},
      {'name': names.last, 'lat': 45.01, 'lon': -78},
    ]);
    SharedPreferences.setMockInitialValues({'haley_sensor_places_v1': places});
    const channel = MethodChannel('haley/sensor_record');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async =>
        call.method == 'blob' ? places : null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    String? csv;
    int at(int hours) => now.add(Duration(hours: hours)).millisecondsSinceEpoch;
    final r = HaleySensorRecord(clock: () => now, status: () async => {'environment': true},
        query: (_, _) async => [
          {'t': at(-1), 'light_lux': 12, 'lat': 45, 'lon': -78},
          {'t': at(0), 'light_lux': 17, 'lat': 45.01, 'lon': -78},
          {'t': at(0), 'battery_pct': 91, 'lat': 45, 'lon': -78},
          {'t': at(1), 'light_lux': 250, 'lat': 45, 'lon': -78},
        ],
        saveTable: (result, _) async { csv = result; return 'synthetic.csv'; });
    final answer = await r.answer('export the sensor record to a csv');
    expect(answer?.spoken, contains('Saved 2 readings'));
    expect(csv?.split('\n'), [
      'Time,Light (lx),Place',
      '2026-12-11 17:00,12,"North, ""Quiet"" Lab"',
      "2026-12-11 18:00,17,'=Literal place",
    ]);
    expect(HaleyTableText.parse(csv!)?.map((row) => row.last), [
      'Place', names.first, "'${names.last}",
    ]);
  });

  test('spoken yesterday and last week stop before the next local period starts', () async {
    final now = DateTime(2026, 11, 2, 12);
    final today = DateTime(2026, 11, 2);
    final midnight = today.millisecondsSinceEpoch;
    final read = <(DateTime, DateTime)>[];
    String? written;
    final r = HaleySensorRecord(clock: () => now, status: () async => {'environment': true},
        query: (from, to) async {
          read.add((from, to));
          return [
            {'t': midnight - 1, 'light_lux': 12},
            {'t': midnight, 'light_lux': 99},
          ];
        }, saveTable: (csv, _) async { written = csv; return 'day.csv'; });
    expect(r.span('last week')?.from, DateTime(2026, 10, 26));
    expect(r.span('last week')?.to.millisecondsSinceEpoch, midnight - 1);
    expect(r.span('last night')?.from, DateTime(2026, 11, 1, 18));
    expect(r.span('last night')?.to, DateTime(2026, 11, 2, 7, 59, 59, 999));
    final answer = await r.answer('export the sensor record to a csv yesterday');
    expect(read.single.$1, DateTime(2026, 11, 1));
    expect(read.single.$2.millisecondsSinceEpoch, midnight - 1);
    expect(answer?.spoken, contains('Saved 1 reading'));
    expect(written, contains(',12'));
    expect(written, isNot(contains(',99')));
  });

  // A day and a half of 15-minute rounds: light follows daylight, battery temperature follows
  // light (positive), battery charge falls as light rises (negative); steps climb in the day.
  List<Map<String, Object?>> record() {
    final rows = <Map<String, Object?>>[];
    var steps = 1000.0;
    for (var t = now.subtract(const Duration(hours: 36)); t.isBefore(now); t = t.add(const Duration(minutes: 15))) {
      final day = math.max(0.0, math.sin((t.hour + t.minute / 60 - 6) / 12 * math.pi));
      if (t.hour >= 8 && t.hour < 20) steps += 120;
      rows.add({
        't': t.millisecondsSinceEpoch,
        'light_lux': 20 + 800 * day,
        'battery_c': 24 + 8 * day + (t.minute % 30 == 0 ? 0.3 : -0.3),
        'battery_pct': 90 - 40 * day,
        'steps_total': steps,
        'movement_ms2': t.hour >= 8 && t.hour < 20 ? 1.5 : 0.05,
        'wifi_count': 6,
        'wifi_fp': t.hour < 12 ? '["aa11:-40","bb22:-55","cc33:-70"]' : '["dd44:-45","ee55:-60","cc33:-75"]',
      });
    }
    return rows;
  }

  HaleySensorRecord make({Map<String, Object?>? status, List<String>? shown,
          Map<String, Object?>? here, List<String>? saved}) =>
      HaleySensorRecord(
        clock: () => now,
        sampleNow: () async => here,
        saveTable: (csv, about) async {
          saved?.add(csv);
          return 'Sensor record Dec 11.csv';
        },
        status: () async => status ?? {'environment': true, 'battery': true, 'step_tracking': true, 'precise_location': false},
        query: (from, to) async => [
          for (final r in record())
            if ((r['t'] as int) >= from.millisecondsSinceEpoch && (r['t'] as int) < to.millisecondsSinceEpoch) r
        ],
        chart: (csv) async => Uint8List.fromList([1, 2, 3]),
        show: (png, label) async => shown?.add(label),
        desk: SensorDesk(clock: () => now),
        forget: () async => 3,
      );
  const all = {'environment': true, 'battery': true, 'motion': true, 'step_tracking': true, 'nearby_radios': true, 'precise_location': false};

  test('takes chart, compare, pattern and record words; leaves single readings and other talk', () {
    final r = make();
    for (final t in [
      'show my light levels today',
      'chart my battery temperature over the last 3 days',
      'Compare battery temperature and light this week',
      'how was the air pressure yesterday',
      'graph my steps',
      'what patterns do you see in my sensor data',
      'any trends in my sensor readings?',
      'how many steps have I taken today',
      'what sensors are you recording',
      'take a sensor reading now',
      'delete my sensor record',
    ]) {
      expect(r.wants(t), isTrue, reason: t);
    }
    for (final t in [
      'what is the battery level',
      'how bright is it',
      'turn on the light',
      'show my photos from yesterday',
      'compare these two documents',
      'what is the air pressure',
      'charge my phone',
    ]) {
      expect(r.wants(t), isFalse, reason: t);
    }
  });

  test('names the longest stream phrase, in the order said', () {
    expect(HaleySensorRecord.named('compare battery temperature and light').map((s) => s.key), ['battery_c', 'light_lux']);
    expect(HaleySensorRecord.named('chart the charging current').map((s) => s.key), ['battery_ma']);
    expect(HaleySensorRecord.named('chart my battery').map((s) => s.key), ['battery_pct']);
    expect(HaleySensorRecord.named('show light and room temperature').map((s) => s.key), ['light_lux', 'room_c']);
  });

  test('steps use the increments from the saved chart, including summarized bins', () async {
    const channel = MethodChannel('haley/sensor_record');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'buckets') return null;
      expect(call.arguments['streams'], ['steps_total']);
      return {'steps_total': [
        {'start': DateTime(2026, 12, 11, 8).millisecondsSinceEpoch, 'n': 4, 'inc': 480.0},
        {'start': DateTime(2026, 12, 11, 9).millisecondsSinceEpoch, 'n': 36, 'inc': 4320.0, 'coarse': true},
      ]};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final a = (await make().answer('how many steps have I taken today'))!;
    expect(a.spoken, '4800 steps today, from the sensor record. Some older readings are summarized.');
  });

  test('a cancelled Android check cannot erase the whole sensor record', () async {
    final prior = HaleyOwnerCheck.instance;
    final entered = Completer<void>();
    final resume = Completer<String?>();
    HaleyOwnerCheck.instance = _DelayedOwnerCheck(entered, resume);
    addTearDown(() {
      HaleyOwnerCheck.instance = prior;
      HaleyQuestions.instance.clear();
    });
    var writes = 0;
    final record = HaleySensorRecord(forget: () async { writes++; return 1; });
    var active = true;
    expect((await record.answer('delete my sensor record', stillActive: () => active))?.spoken,
        contains('Say yes or no'));
    final result = record.answer('yes', stillActive: () => active);
    await entered.future;
    active = false;
    resume.complete(null);
    expect((await result)?.spoken, 'Nothing was deleted.');
    expect(writes, 0);
  });

  test('deleting the record asks first, and no keeps it', () async {
    final r = make();
    expect((await r.answer('delete my sensor record'))!.spoken, contains('Say yes or no'));
    expect(r.wants('no'), isTrue);
    expect((await r.answer('no'))!.spoken, 'Kept. Nothing was deleted.');
    expect(r.wants('yes'), isFalse);
    await r.answer('erase the sensor data');
    expect((await r.answer('yes'))!.spoken, 'Deleted the sensor record (3 day files).');
  });

  test('place words are taken only when they are about places', () {
    final r = make();
    for (final t in ['this room is the kitchen', 'remember this place as my office', 'call this place home', 'which room am i in',
        'where have I been today', 'how long was I in the kitchen today', 'where did I spend my time this week',
        'forget my named places', 'save my sensor data as a spreadsheet', 'export the sensor record to a csv',
        'chart my movement today', 'show the wifi networks nearby over the last 2 days']) {
      expect(r.wants(t), isTrue, reason: t);
    }
    for (final t in ['this is great', 'this is the kitchen sink manual', 'save this as a document', 'where am i', 'where was i',
        'call mom', 'remember this', 'what wifi am i on']) {
      expect(r.wants(t), isFalse, reason: t);
    }
  });

  test('named rooms by Wi-Fi fingerprint: teach, which room now, and time in each', () async {
    final r = make(status: all, shown: [], here: {'t': 0, 'wifi_fp': '["aa11:-42","bb22:-50","cc33:-71"]'});
    expect((await r.answer('this room is the kitchen'))!.spoken, startsWith('Learned "kitchen" from 3 nearby radios'));
    final office = make(status: all, here: {'t': 0, 'wifi_fp': '["dd44:-44","ee55:-61"]'});
    await office.answer('remember this place as my office');
    expect((await office.answer('which room am I in'))!.spoken, 'You look to be in the office.');
    expect(r.wants('am i in the kitchen'), isTrue);
    expect((await r.answer('am i in the office'))!.spoken, 'No, this looks like the kitchen.');
    final where = (await r.answer('where have I been today'))!;
    // Midnight to noon in the kitchen, noon to 6 PM in the office.
    expect(where.spoken, contains('kitchen 12 hours'));
    expect(where.spoken, contains('office 6 hours'));
    expect((await r.answer('how long was I in the office today'))!.spoken, 'About 6 hours at the office today.');
    expect((await r.answer('what patterns do you see in my sensor data'))!.spoken, contains('Most time at kitchen'));
    expect((await r.answer('forget my named places'))!.spoken, startsWith('Forgot'));
    expect((await r.answer('where have I been today'))!.spoken, startsWith('You have not named'));
  });

  test('a place cannot be learned with no radios or fix, nor with those groups off', () async {
    expect((await make(status: all, here: {'t': 0}).answer('this room is the den'))!.spoken, contains('cannot learn this place'));
    expect((await make(status: {'battery': true}).answer('this room is the den'))!.spoken, contains('Nearby Wi-Fi and Bluetooth'));
  });

  test('the record saved as a table to open and edit, with the place column', () async {
    final saved = <String>[];
    final r = make(status: all, saved: saved, here: {'t': 0, 'wifi_fp': '["aa11:-42","bb22:-50"]'});
    await r.answer('this room is the kitchen');
    final a = (await r.answer('save my sensor data as a spreadsheet'))!;
    expect(a.spoken, startsWith('Saved 144 readings over the last 30 days as "Sensor record Dec 11.csv"'));
    final lines = saved.single.split('\n');
    expect(lines.first, startsWith('Time,Light (lx),'));
    expect(lines.first, endsWith(',Place'));
    expect(lines[1], endsWith(',kitchen'));
    expect(lines.length, 145);
  });

  test('the calendar is compared at the same hours and by whole days, and an order is never a question', () async {
    Map<String, Object?> event(int day, int hour) => {
          'title': 'PRIVATE_TITLE',
          'begin': DateTime(2026, 12, day, hour).millisecondsSinceEpoch,
          'end': DateTime(2026, 12, day, hour + 2).millisecondsSinceEpoch,
          'allDay': false,
        };
    // Ten days: on event days the battery runs warmer from 10 to 12 and there are more steps.
    final rows = <Map<String, Object?>>[];
    var steps = 0.0;
    const busy = [2, 4, 7, 9];
    for (var t = DateTime(2026, 12); t.isBefore(DateTime(2026, 12, 11)); t = t.add(const Duration(minutes: 15))) {
      final on = busy.contains(t.day);
      if (t.hour >= 9 && t.hour < 19) steps += on ? 200 : 100;
      rows.add({
        't': t.millisecondsSinceEpoch,
        'steps_total': steps,
        'battery_c': 25 + (t.hour >= 8 && t.hour < 20 ? 3 : 0) + (on && t.hour >= 10 && t.hour < 12 ? 5.0 : 0.0),
        'light_lux': t.hour >= 8 && t.hour < 20 ? 500 : 5,
      });
    }
    final asked = <bool>[];
    ({List<Map<String, Object?>>? events, String? error}) cal = (events: [for (final d in busy) event(d, 10)], error: null);
    final r = HaleySensorRecord(
      clock: () => now,
      status: () async => {'environment': true, 'battery': true, 'step_tracking': true},
      query: (from, to) async => rows,
      desk: SensorDesk(clock: () => now, fetch: (keys, from, until, width) async {
        if (keys.length != 1 || keys.single != 'steps_total') return {};
        return {'steps_total': [
          for (var day = 1; day <= 10; day++)
            SensorBin(DateTime(2026, 12, day, 11), n: 5, inc: busy.contains(day) ? 8000 : 4000),
        ]};
      }),
      calendar: (from, to, {required ask}) async {
        asked.add(ask);
        return cal;
      },
    );
    for (final t in ['compare my steps with my calendar', 'do I walk more on days with meetings', 'is my battery temperature higher during meetings']) {
      expect(r.wants(t), isTrue, reason: t);
    }
    for (final t in ['turn off wifi during meetings', 'what meetings do I have', 'mute my phone during events', 'add a meeting to my calendar']) {
      expect(r.wants(t), isFalse, reason: t);
    }
    final walk = (await r.answer('do I walk more on days with meetings?'))!;
    expect(walk.spoken, contains('about 8000 steps, and 4000 on days without'));
    expect(walk.spoken, isNot(contains('PRIVATE_TITLE')));
    expect(walk.result?['privateRead'], isTrue);
    expect((await r.answer('is my battery temperature higher during meetings'))!.spoken, contains('higher during events: 33 °C, against 28 °C'));
    // Daylight is the same at those hours with or without an event: no difference is claimed.
    expect((await r.answer('compare light with my calendar'))!.spoken, contains('about the same'));
    expect(asked, everyElement(isTrue));
    // Patterns use it without bringing up Android's question, and do without it.
    asked.clear();
    expect((await r.answer('what patterns do you see in my sensor data'))!.spoken, contains('on days without'));
    cal = (events: null, error: 'Calendar access is off.');
    expect((await r.answer('what patterns do you see in my sensor data'))!.spoken, isNot(contains('Calendar')));
    expect(asked, [false, false]);
    expect((await r.answer('compare my steps with my calendar'))!.spoken, 'Calendar access is off.');
  });
}
