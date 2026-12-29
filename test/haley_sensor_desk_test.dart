import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_insight.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:private_agent/services/haley_sensor_words.dart';
import 'package:private_agent/widgets/haley_sensor_chart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/sensor_record');
  final now = DateTime(2026, 12, 13, 18); // a Sunday
  final store = <String, Object?>{};
  late List<Object?> alerts;
  var status = <String, Object?>{'environment': true, 'battery': true, 'step_tracking': true};

  setUp(() {
    store.clear();
    alerts = [];
    status = {'environment': true, 'battery': true, 'step_tracking': true};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      final a = (c.arguments as Map?) ?? const {};
      switch (c.method) {
        case 'blob':
          return store[a['name']];
        case 'setBlob':
          store['${a['name']}'] = a['text'];
          return true;
        case 'alerts':
          return alerts;
        case 'setAlerts':
          alerts = a['list'] as List;
          return true;
        case 'mayAlert':
          return true;
        case 'status':
          return status;
      }
      return null;
    });
  });

  test('a rolling chart excludes readings before its exact start and at its end', () async {
    final start = DateTime(2026, 12, 13, 9, 7);
    final end = start.add(const Duration(hours: 1));
    final samples = [
      (start.subtract(const Duration(minutes: 4)), 999),
      (start.add(const Duration(minutes: 2)), 20),
      (end, 4000),
    ];
    final hits = <Object?, Object?>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'buckets');
      final a = call.arguments as Map;
      hits.addAll(a);
      final lo = a['from'] as int, hi = a['to'] as int, width = a['bucketMs'] as int;
      final origin = (a['chartOrigin'] as int?) ?? lo;
      final selected = [
        for (final (at, value) in samples)
          if (at.millisecondsSinceEpoch >= lo &&
              (a['chartOrigin'] != null ? at.millisecondsSinceEpoch < hi : at.millisecondsSinceEpoch <= hi))
            (origin + (at.millisecondsSinceEpoch - origin) ~/ width * width, value),
      ];
      return {
        'light_lux': [
          for (final (bucket, value) in selected)
            {'start': bucket, 'n': 1, 'mean': value, 'min': value, 'max': value},
        ],
      };
    });
    final view = await SensorQueries.run(
      const SensorQuery(['light_lux'], times: SensorTimes('hour', 1)),
      now: end,
    );
    expect(view.lines.single.values.whereType<double>(), [20]);
    expect(hits['from'], start.millisecondsSinceEpoch);
    expect(hits['to'], end.millisecondsSinceEpoch);
    expect(hits['chartOrigin'], DateTime(2026, 12, 13, 9).millisecondsSinceEpoch);
  });

  test('last seven days preserves the local clock time down to the selected instant', () {
    final end = DateTime(2026, 12, 13, 11, 7, 28, 560);
    final from = SensorTimes.week.at(end).from;
    expect(from, DateTime(2026, 12, 6, 11, 7, 28, 560));
  });

  // Light follows the day; the battery is warmer an hour after it is bright; room temperature is noise.
  double day(DateTime t) => math.max(0, math.sin((t.hour + t.minute / 60 - 6) / 12 * math.pi));
  Future<Map<String, List<SensorBin>>> fetch(List<String> keys, DateTime from, DateTime to, Duration width) async {
    final out = {for (final k in keys) k: <SensorBin>[]};
    for (var t = from; t.isBefore(to); t = t.add(width)) {
      void put(String k, double v) => out[k]?.add(SensorBin(t, n: 4, mean: v, min: v - 1, max: v + 1, sum: v * 4, inc: v, last: v));
      put('light_lux', 20 + 800 * day(t));
      put('battery_c', 24 + 8 * day(t));
      put('charging', t.hour < 6 ? 1 : 0);
      put('steps_total', t.hour >= 8 && t.hour < 20 ? 100 : 0);
    }
    return out;
  }

  SensorDesk desk({List<String>? shown, List<String>? saved, Future<SensorFindings> Function(Map<String, List<SensorBin>>, DateTime)? mine}) => SensorDesk(
      fetch: fetch, clock: () => now,
      show: (png, label) async {
        expect(png.length, greaterThan(1000));
        shown?.add(label);
      },
      saveTable: (csv, about) async {
        saved?.add(csv);
        return 'chart.csv';
      },
      mine: mine ?? (h, at) async => SensorMining.look(h, at));

  const lightFinding = SensorInsight(InsightKind.together, 'old-light',
      'An older light comparison.', ['light_lux'], 0.8, SensorQuery(['light_lux']));
  const batteryFinding = SensorInsight(InsightKind.together, 'battery',
      'A battery comparison.', ['battery_c'], 0.7, SensorQuery(['battery_c']));

  test('an erase during analysis cannot publish a stale finding', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final waiting = Completer<void>();
    final analysis = Completer<SensorFindings>();
    final d = SensorDesk(clock: () => now, erasedStreams: erases.stream,
        fetch: (_, _, _, _) async => {},
        mine: (_, _) { waiting.complete(); return analysis.future; })
      ..noticeAllowed = () => false;
    store['sensor_findings'] = jsonEncode({
      'at': now.millisecondsSinceEpoch, 'days': 2, 'found': [batteryFinding.toJson()],
    });
    final work = d.lookAgain(force: true);
    await waiting.future;
    erases.add('light_lux');
    analysis.complete(const SensorFindings([lightFinding], days: 2, tested: 1));
    await work;
    expect(d.findings.map((f) => f.id), ['battery']);
    expect(store['sensor_findings'], isNot(contains('old-light')));
    d.dispose();
    await erases.close();
  });

  test('a blob already in flight cannot restore coverage or feedback for a selectively erased input', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final started = Completer<void>();
    final pending = Completer<String>();
    final d = SensorDesk(clock: () => now, erasedStreams: erases.stream, fetch: fetch)
      ..noticeAllowed = () => false;
    addTearDown(() async {
      d.dispose();
      await erases.close();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'blob' && call.arguments['name'] == 'sensor_findings') {
        started.complete();
        return pending.future;
      }
      return null;
    });
    final load = d.load();
    await started.future;
    erases.add('light_lux');
    pending.complete(jsonEncode({
      'at': now.millisecondsSinceEpoch, 'days': 14, 'tested': 6,
      'offered': now.millisecondsSinceEpoch, 'offeredId': lightFinding.id,
      'opinions': {lightFinding.id: 'yes', batteryFinding.id: 'no'},
      'found': [lightFinding.toJson(), batteryFinding.toJson()],
    }));
    await load;
    expect(d.findings.map((finding) => finding.id), [batteryFinding.id]);
    expect(d.lookedAt, isNull, reason: 'a fresh analysis must not be delayed by erased inputs');
    expect(d.lookedDays, 0);
    expect(d.lookedTests, 0);
    expect(d.offeredAt, isNull);
    expect(d.opinions, {batteryFinding.id: 'no'});
  });

  test('a late findings reload cannot overwrite the newer scrubbed result', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final started = Completer<void>();
    final pending = Completer<String>();
    var reads = 0;
    final d = SensorDesk(clock: () => now, erasedStreams: erases.stream, fetch: fetch)
      ..noticeAllowed = () => false;
    addTearDown(() async {
      d.dispose();
      await erases.close();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'blob' || call.arguments['name'] != 'sensor_findings') return null;
      if (++reads == 1) {
        started.complete();
        return pending.future;
      }
      return jsonEncode({'at': now.millisecondsSinceEpoch, 'days': 1,
        'found': [batteryFinding.toJson()]});
    });
    final older = d.load();
    await started.future;
    erases.add('light_lux');
    await d.load();
    pending.complete(jsonEncode({'at': now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
      'days': 14, 'found': [lightFinding.toJson()]}));
    await older;
    expect(d.findings.map((finding) => finding.id), [batteryFinding.id]);
    expect(d.lookedAt, now);
    expect(d.lookedDays, 1);
  });

  test('a full history erase drops orphaned feedback in an already pending load', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final started = Completer<void>();
    final pending = Completer<String>();
    final d = SensorDesk(clock: () => now, erasedStreams: erases.stream, fetch: fetch)
      ..noticeAllowed = () => false;
    addTearDown(() async {
      d.dispose();
      await erases.close();
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'blob' || call.arguments['name'] != 'sensor_findings') return null;
        started.complete();
        return pending.future;
      });
    final load = d.load();
    await started.future;
    erases.add(SensorDesk.allHistory);
    pending.complete(jsonEncode({'at': now.millisecondsSinceEpoch, 'found': [],
      'opinions': {'orphaned-feedback': 'yes'}}));
    await load;
    expect(d.opinions, isEmpty);
    expect(d.lookedAt, isNull);
  });

  test('erasing a spoken finding retires its old references without erasing other findings', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final d = SensorDesk(clock: () => now, erasedStreams: erases.stream, fetch: fetch)
      ..noticeAllowed = () => false;
    store['sensor_findings'] = jsonEncode({
      'at': now.millisecondsSinceEpoch, 'days': 2,
      'found': [lightFinding.toJson(), batteryFinding.toJson()],
    });
    expect((await d.noticed()).spoken, contains('older light'));
    expect(d.wants('show me that'), isTrue);
    erases.add('light_lux');
    expect(d.wants('show me that'), isFalse);
    expect(d.findings.map((f) => f.id), ['battery']);
    d.dispose();
    await erases.close();
  });

  test('an erase while a spoken chart loads suppresses its old words and picture', () async {
    final erases = StreamController<String>.broadcast(sync: true);
    final pending = Completer<Map<String, List<SensorBin>>>();
    final started = Completer<void>();
    var shown = false;
    final d = SensorDesk(clock: () => now, erasedStreams: erases.stream,
        fetch: (_, _, _, _) { started.complete(); return pending.future; },
        show: (_, _) async { shown = true; })
      ..noticeAllowed = () => false;
    final chart = d.answer('chart my light today');
    await started.future;
    erases.add('light_lux');
    pending.complete({'light_lux': [SensorBin(now.subtract(const Duration(minutes: 1)), n: 1, mean: 123)]});
    final answer = await chart;
    expect(answer?.spoken, contains('history changed'));
    expect(answer?.display, isNull);
    expect(shown, isFalse);
    d.dispose();
    await erases.close();
  });

  test('a question is read whole: streams, span, filter, grouping and form', () {
    SensorQuery ask(String t) => SensorWords.ask(t, now)!;
    var q = ask('compare battery temperature and light this week by hour of day only while charging');
    expect(q.streams, ['battery_c', 'light_lux']);
    expect(q.times, const SensorTimes('calendar week', 1));
    expect(q.group, SensorGroupBy.hourOfDay);
    expect(q.filters.single.key, 'charging');
    q = ask('show my light against last week');
    expect(q.against, isTrue);
    expect(q.times, SensorTimes.week);
    q = ask('show a scatter of light and battery temperature over the last 3 days');
    expect(q.form, SensorForm.scatter);
    expect(q.times, const SensorTimes('day', 3));
    q = ask('chart my battery at night over the last two weeks');
    expect(q.filters.single.fromHour, 22);
    expect(q.times, const SensorTimes('day', 14));
    expect(ask('graph my steps').form, SensorForm.bars);
    for (final t in ['what is the battery level', 'turn on the light', 'show my photos from yesterday', 'compare these two documents', 'what is the air pressure', 'charge my phone']) {
      expect(SensorWords.ask(t, now), isNull, reason: t);
    }
    // Kept and read back as the same question.
    expect(jsonEncode(SensorQuery.fromJson(jsonDecode(jsonEncode(ask('chart my battery at night over the last two weeks').toJson())) as Map<String, Object?>).toJson()),
        jsonEncode(ask('chart my battery at night over the last two weeks').toJson()));
  });

  test('the chart that is up is changed a step at a time, and other talk is left alone', () {
    var q = const SensorQuery(['battery_c']);
    SensorQuery step(String t) => q = SensorWords.step(t, q, now)!.$1;
    expect(step('add light').streams, ['battery_c', 'light_lux']);
    expect(step('now the last 30 days').times, const SensorTimes('day', 30));
    expect(step('only while charging').filters.single.said, 'while charging');
    expect(step('by hour of day').group, SensorGroupBy.hourOfDay);
    expect(step('make it a scatter').form, SensorForm.scatter);
    expect(step('take out the light').streams, ['battery_c']);
    expect(q.form, SensorForm.line);
    expect(step('all times').filters, isEmpty);
    expect(step('smooth it').shape, SensorShape.smooth);
    expect(step('compare it with last week').against, isTrue);
    expect(step('as a table').form, SensorForm.table);
    expect(step('zoom in on yesterday').times, const SensorTimes('calendar day', 1, back: 1));
    for (final t in ['book a table for two', 'what time is it', 'call mom', 'play some music', 'add milk to my shopping list', 'turn it off', 'show my steps today',
        'remind me yesterday was good', 'what is the weather today', 'turn off the light', 'hide the keyboard']) {
      expect(SensorWords.step(t, q, now), isNull, reason: t);
    }
  });

  test('levels: sensor, way, figure, unit and how long', () {
    expect(SensorWords.level('you hear a doorbell'), (key:'sound_doorbell', over:true, level:0.5, holdMinutes:0));
    expect(SensorWords.level('the doorbell rings'), isNotNull);
    expect(SensorWords.level('you hear a voice'), isNull);
    expect(SensorWords.level('my battery goes over 42 degrees for 5 minutes'), (key: 'battery_c', over: true, level: 42.0, holdMinutes: 5));
    expect(SensorWords.level('the battery drops below 20 percent'), (key: 'battery_pct', over: false, level: 20.0, holdMinutes: 0));
    expect(SensorWords.level('the room temperature is higher than 80 fahrenheit')!.level, closeTo(26.67, 0.01));
    expect(SensorWords.level('wifi signal is weaker than 80'), (key: 'wifi_rssi', over: false, level: -80.0, holdMinutes: 0));
    expect(SensorWords.level('my steps go over 10000'), isNull); // only ever rises since the phone started
    expect(SensorWords.level('it rains'), isNull);
  });

  test('gaps stay gaps, filters drop what they do not know, counters add and spans line up', () async {
    final from = DateTime(2026, 12, 12), to = DateTime(2026, 12, 13);
    final pieces = {
      'light_lux': [for (var h = 0; h < 24; h++) if (h != 5) SensorBin(DateTime(2026, 12, 12, h), n: 1, mean: h.toDouble())],
      'charging': [for (var h = 0; h < 12; h++) SensorBin(DateTime(2026, 12, 12, h), n: 1, mean: 1)],
    };
    final v = SensorQueries.shape(const SensorQuery(['light_lux'], bucket: SensorBucket.hour), pieces, from, to);
    expect(v.lines.single.values[5], isNull);
    expect(v.lines.single.values[6], 6);
    final f = SensorQueries.shape(const SensorQuery(['light_lux'], bucket: SensorBucket.hour, filters: [SensorFilter(key: 'charging', over: 0.5, said: '')]), pieces, from, to);
    expect(f.lines.single.values.sublist(12), everyElement(isNull));
    final steps = await SensorQueries.run(const SensorQuery(['steps_total'], times: SensorTimes('calendar day', 1, back: 1), bucket: SensorBucket.day), fetch: fetch, now: now);
    expect(steps.lines.single.values, [4800]); // 48 quarter hours of 100
    final both = await SensorQueries.run(const SensorQuery(['battery_c'], against: true), fetch: fetch, now: now);
    expect(both.lines.length, 2);
    expect(both.lines[1].values[40], both.lines[0].values[40]); // the same shape a day before
  });

  test('a chart by voice, changed, undone, saved, opened and exported', () async {
    final shown = <String>[], saved = <String>[];
    final d = desk(shown: shown, saved: saved);
    await d.load();
    final a = (await d.answer('show my light today'))!;
    expect(a.spoken, startsWith('Light: '));
    expect(a.display, startsWith('Time (local),Light (lx)'));
    expect(a.result?['privateRead'], isTrue);
    final b = (await d.answer('add battery temperature'))!;
    expect(b.spoken, startsWith('Added battery temperature.'));
    expect(b.spoken, contains('rose and fell together'));
    expect(b.spoken, contains('does not say one causes the other'));
    expect(shown.last, 'Light and Battery temperature today');
    expect(d.wants('save this as warm light'), isTrue);
    expect((await d.answer('save this as warm light'))!.spoken, startsWith('Saved as warm light'));
    expect((await d.answer('save this as a spreadsheet'))!.spoken, contains('chart.csv'));
    expect(saved.single, contains('Battery temperature'));
    // Another engine sees it, sealed in the record.
    final other = desk(shown: shown);
    await other.load();
    expect(other.wants('show my warm light chart'), isTrue);
    expect((await other.answer('show my warm light chart'))!.spoken, contains('Battery temperature'));
    expect((await other.answer('delete the warm light chart'))!.spoken, startsWith('Deleted'));
    expect(other.charts, isEmpty);
    // Nothing up: the same words are not the desk's.
    expect(desk().wants('save this as warm light'), isFalse);
    expect(desk().wants('make it a table'), isFalse);
  });

  test('what is off is said and left out', () async {
    status = {'battery': true};
    expect((await desk().answer('chart my light today'))!.spoken, contains('Light is not being recorded'));
    final both = (await desk().answer('compare light and battery temperature today'))!;
    expect(both.spoken, startsWith('Battery temperature:'));
    expect(both.spoken, endsWith('Light is not being recorded.'));
    status = {};
    expect((await desk().answer('chart my light today'))!.spoken, startsWith('The sensor record is off.'));
  });

  test('alerts are set, listed and stopped by voice, with the record off too', () async {
    status = {};
    final d = desk();
    expect(d.wants('tell me if my battery goes over 42 degrees'), isTrue);
    expect(d.wants('tell me when it rains'), isFalse);
    expect((await d.answer('tell me if my battery goes over 42 degrees'))!.spoken, contains('battery temperature over 42°C'));
    expect(alerts.single, containsPair('over', 42.0));
    expect((await d.answer('tell me when the wifi signal is below 80'))!.spoken, contains('only read while it is being recorded'));
    expect((await d.answer('what sensor alerts do i have'))!.spoken, contains('Battery temperature over 42°C'));
    expect(d.wants('cancel all alerts'), isFalse); // could be the clock's
    expect((await d.answer('stop the battery temperature alert'))!.spoken, startsWith('Stopped'));
    expect(alerts, isEmpty);
  });

  // ---- the pattern finder ------------------------------------------------------------------

  Map<String, List<SensorBin>> planted(int seed, {required bool real}) {
    final r = math.Random(seed);
    double noise() => r.nextDouble() + r.nextDouble() + r.nextDouble() - 1.5;
    final start = DateTime(2026, 11, 1);
    final light = <SensorBin>[], warm = <SensorBin>[], air = <SensorBin>[];
    var last = 0.0;
    for (var h = 0; h < 42 * 24; h++) {
      final t = start.add(Duration(hours: h));
      final x = noise();
      light.add(SensorBin(t, n: 4, mean: 300 + 200 * day(t) + 100 * x));
      warm.add(SensorBin(t, n: 4, mean: 25 + 3 * day(t) + (real ? 2 * last : 0) + noise()));
      air.add(SensorBin(t, n: 4, mean: 1010 + noise()));
      last = x;
    }
    return {'light_lux': light, 'battery_c': warm, 'pressure_hpa': air};
  }

  test('a planted pattern is found with its delay; noise and the shared day are not', () {
    final f = SensorMining.look(planted(1, real: true), now);
    final hit = f.found.where((i) => i.kind == InsightKind.together && i.keys.toSet().containsAll({'light_lux', 'battery_c'})).toList();
    expect(hit, hasLength(1));
    expect(hit.single.text, contains('hour'));
    expect(f.found.where((i) => i.kind == InsightKind.together && i.keys.contains('pressure_hpa')), isEmpty);
    var false_ = 0;
    for (var s = 10; s < 30; s++) {
      false_ += SensorMining.look(planted(s, real: false), now).found.where((i) => i.kind == InsightKind.together).length;
    }
    expect(false_, lessThanOrEqualTo(2), reason: 'of 60 pairs of nothing');
  });

  test('"what have you noticed": told, shown, and not told again when the owner says so', () async {
    const f = SensorInsight(InsightKind.together, 'a', 'Battery temperature rises with light.', ['battery_c', 'light_lux'], 0.9, SensorQuery(['battery_c', 'light_lux'], times: SensorTimes.week));
    const g = SensorInsight(InsightKind.trend, 'b', 'Steps are going up.', ['steps_total'], 0.5, SensorQuery(['steps_total'], times: SensorTimes.month));
    final d = desk(shown: [], mine: (h, at) async => const SensorFindings([f, g], days: 30, tested: 12));
    expect(d.wants('what have you noticed in my sensor data'), isTrue);
    expect(d.wants('what have you noticed about my battery temperature'), isTrue);
    expect(d.wants('what is new'), isFalse);
    expect((await d.answer('what have you noticed in my sensor data'))!.spoken, 'Battery temperature rises with light. Steps are going up.');
    expect((await d.answer('show me the second one'))!.spoken, startsWith('Steps are going up.'));
    expect((await d.answer("don't tell me that again"))!.spoken, contains('not tell you that one again'));
    expect((await d.answer('what have you noticed in my sensor data'))!.spoken, 'Battery temperature rises with light.');
  });

  test('every chart form draws, light and dark', () async {
    final dir = Directory(Platform.environment['SENSOR_CHART_OUT'] ?? '');
    for (final (name, q) in [
      ('line', const SensorQuery(['battery_c', 'light_lux'], times: SensorTimes.week)),
      ('against', const SensorQuery(['light_lux'], against: true)),
      ('bars', const SensorQuery(['steps_total'], times: SensorTimes.week, form: SensorForm.bars, bucket: SensorBucket.day)),
      ('state', const SensorQuery(['charging'], times: SensorTimes('day', 3))),
      ('scatter', const SensorQuery(['light_lux', 'battery_c'], times: SensorTimes.week, form: SensorForm.scatter)),
      ('heat', const SensorQuery(['light_lux'], times: SensorTimes.month, form: SensorForm.heat)),
      ('table', const SensorQuery(['light_lux', 'battery_c'], form: SensorForm.table)),
      ('empty', const SensorQuery(['room_c'])),
    ]) {
      final v = await SensorQueries.run(q, fetch: fetch, now: now);
      final Uint8List png = (await sensorChartPng(v, dark: name != 'bars' && name != 'heat'))!;
      expect(png.length, greaterThan(500), reason: name);
      if (dir.path.isNotEmpty) File('${dir.path}/$name.png').writeAsBytesSync(png);
    }
  });
}
