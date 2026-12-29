import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sensor_live.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:private_agent/services/haley_sensor_record.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('spoken steps use the same increments as the historical chart', () async {
    final midnight = DateTime(2026, 12, 16);
    final now = DateTime(2026, 12, 16, 1);
    final reads = <(List<String>, DateTime, DateTime)>[];
    final desk = SensorDesk(clock: () => now, fetch: (keys, from, until, width) async {
      reads.add((keys, from, until));
      // Native chart bins already carry the rise against the last recorded
      // sample before midnight, 100. Today's two raw totals are 115 and 130.
      return {'steps_total': [
        SensorBin(midnight, n: 1, inc: 15),
        SensorBin(midnight.add(const Duration(minutes: 15)), n: 1, inc: 15),
      ]};
    });
    addTearDown(desk.dispose);
    var rawReads = 0;
    final record = HaleySensorRecord(clock: () => now, desk: desk,
        status: () async => {'step_tracking': true},
        query: (_, _) async {
          rawReads++;
          return [
            {'t': midnight.millisecondsSinceEpoch, 'steps_total': 115},
            {'t': midnight.add(const Duration(minutes: 15)).millisecondsSinceEpoch, 'steps_total': 130},
          ];
        });
    final result = await record.answer('how many steps have I taken today');
    expect(result?.spoken, '30 steps today, from the sensor record.');
    expect(result?.result?['privateRead'], isTrue);
    expect(rawReads, 0);
    expect(reads.single.$1, ['steps_total']);
    expect(reads.single.$2, midnight);
    expect(reads.single.$3, now.add(const Duration(milliseconds: 1)));
    final view = await desk.view(SensorQuery(['steps_total'], times: SensorTimes.today));
    expect(view.lines.single.values.whereType<double>().fold<double>(0, (a, b) => a + b), 30);
    expect(reads.last.$1, ['steps_total']);
    expect(reads.last.$2, midnight);
    expect(reads.last.$3, now);
  });

  test('app and wake read stored increments, not the live or raw step counter', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final queries = <Object?>[];
    h.answers['haley/sensor_record.status'] = (_) => {'step_tracking': true};
    h.answers['haley/sensor_record.buckets'] = (args) {
      final a = args! as Map;
      queries.add(a['streams']);
      return {'steps_total': [{'start': a['from'], 'n': 2, 'inc': 30}]};
    };
    for (final on in [h.screen, h.card]) {
      await on('how many steps have I taken today');
      expect(h.spoken, '30 steps today, from the sensor record.');
      expect(h.trace.where((call) => call == 'haley/sensor_record.query' ||
          call == 'haley/sensor_record.sampleNow'), isEmpty);
      expect(h.asked, isEmpty);
    }
    expect(queries, [['steps_total'], ['steps_total']]);
  });

  test('Keep History preserves 80 recorded steps separately from 12 new live steps', () async {
    final day = DateTime(2026, 12, 16);
    final now = day.add(const Duration(hours: 1));
    final events = StreamController<Object?>.broadcast(sync: true);
    final originalLive = SensorLive.instance;
    final live = SensorLive(open: (_) => events.stream);
    SensorLive.instance = live;
    final counter = live.watch('steps_total');
    final native = binding.defaultBinaryMessenger;
    const channel = MethodChannel('haley/sensor_record');
    final resets = <Object?>[];
    native.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'restartSensorReading') return null;
      resets.add(call.arguments);
      return 'restarted';
    });
    addTearDown(() async {
      native.setMockMethodCallHandler(channel, null);
      live.release('steps_total');
      SensorLive.instance = originalLive;
      await events.close();
    });

    var saved = [SensorBin(day, n: 2, inc: 80)];
    final desk = SensorDesk(clock: () => now, fetch: (_, _, _, _) async => {'steps_total': saved});
    addTearDown(desk.dispose);
    final record = HaleySensorRecord(clock: () => now, desk: desk,
        status: () async => {'step_tracking': true});
    Future<String?> spoken() async => (await record.answer('how many steps have I taken today'))?.spoken;
    await Future<void>.value();
    events.add({'k': 'steps_total', 'v': [80.0]});
    expect(counter.value?.values, [80]);
    expect(await spoken(), '80 steps today, from the sensor record.');

    await HaleySensorRecord.resetStepCounter();
    expect(resets.single, {'key': 'steps_total', 'source': '', 'erase': false});
    expect(counter.value?.values, [0]);
    events.add({'k': 'steps_total', 'v': [12.0]});
    expect(counter.value?.values, [12]);
    expect(await spoken(), '80 steps today, from the sensor record.');

    saved = [...saved, SensorBin(day.add(const Duration(minutes: 15)), n: 1, inc: 12)];
    expect(await spoken(), '92 steps today, from the sensor record.');
    final view = await desk.view(SensorQuery(['steps_total'], times: SensorTimes.today));
    expect(view.lines.single.values.whereType<double>().fold<double>(0, (a, b) => a + b), 92);
    expect(counter.value?.values, [12]);

    saved = [];
    expect(await spoken(), 'No steps were saved today.');
  });

  test('a pending historical count cannot repeat erased Steps or use raw fallback', () async {
    final day = DateTime(2026, 12, 16);
    final now = day.add(const Duration(hours: 1));
    final changed = StreamController<String>.broadcast(sync: true);
    final pending = Completer<Map<String, List<SensorBin>>>();
    final started = Completer<void>();
    final desk = SensorDesk(clock: () => now, erasedStreams: changed.stream,
      fetch: (_, _, _, _) { started.complete(); return pending.future; });
    addTearDown(() async { desk.dispose(); await changed.close(); });
    final record = HaleySensorRecord(clock: () => now, desk: desk,
        status: () async => {'step_tracking': true},
        query: (_, _) async => throw StateError('No raw counter fallback'));
    final answer = record.answer('how many steps have I taken today');
    await started.future;
    changed.add('steps_total');
    pending.complete({'steps_total': [SensorBin(day, n: 2, inc: 983)]});
    final result = await answer;
    expect(result?.spoken, 'Steps history changed while I was reading it. Ask again.');
    expect(result?.spoken, isNot(contains('983')));
  });
}
