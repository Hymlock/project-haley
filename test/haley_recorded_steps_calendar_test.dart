import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sensor_desk.dart';
import 'package:private_agent/services/haley_sensor_query.dart';
import 'package:private_agent/services/haley_sensor_record.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Steps and calendar uses settled chart increments, not a changed raw origin', () async {
    final now = DateTime(2026, 12, 10, 12);
    DateTime at(int day) => DateTime(2026, 12, day, 10);
    final busy = [2, 4];
    final settled = [
      for (var day = 2; day <= 5; day++)
        SensorBin(at(day), n: 3, inc: busy.contains(day) ? 20 : 10),
      SensorBin(at(10), n: 3, inc: 5555),
    ];
    var bins = 0;
    var raw = 0;
    Completer<void>? entered, release;
    final erased = StreamController<String>.broadcast(sync: true);
    final desk = SensorDesk(clock: () => now, erasedStreams: erased.stream,
        fetch: (keys, from, until, width) async {
      bins++;
      expect(keys, ['steps_total']);
      expect(until, DateTime(2026, 12, 10), reason: 'do not compare the incomplete current day');
      entered?.complete();
      await release?.future;
      return {'steps_total': [
        for (final b in settled)
          if (!b.at.isBefore(from) && b.at.isBefore(until)) b,
      ]};
    });
    addTearDown(() async { desk.dispose(); await erased.close(); });
    final rows = [
      for (final (day, value) in [(1, 1000), (2, 20), (3, 30), (4, 740), (5, 750)])
        <String, Object?>{'t': at(day).millisecondsSinceEpoch, 'steps_total': value},
    ];
    final record = HaleySensorRecord(clock: () => now, desk: desk,
      status: () async => {'step_tracking': true},
      query: (_, __) async { raw++; return rows; },
      calendar: (_, __, {required ask}) async => (events: [
        for (final day in busy) <String, Object?>{
          'title': 'Synthetic private event',
          'begin': at(day).millisecondsSinceEpoch,
          'end': at(day).add(const Duration(hours: 1)).millisecondsSinceEpoch,
        },
      ], error: null),
    );
    final out = await record.answer('do I walk more on days with meetings?');
    expect(out?.spoken, contains('about 20 steps, and 10 on days without'));
    expect(out?.spoken, isNot(contains('365')));
    expect(out?.spoken, isNot(contains('Synthetic private event')));
    expect(out?.result?['privateRead'], isTrue);
    expect(bins, 1);
    expect(raw, 0);

    entered = Completer<void>();
    release = Completer<void>();
    final stale = record.answer('do I walk more on days with meetings?');
    await entered.future;
    erased.add('steps_total');
    release.complete();
    final afterErase = await stale;
    expect(afterErase?.spoken, contains('could not verify the saved Steps'));
    expect(afterErase?.spoken, isNot(contains('20 steps')));
    expect(afterErase?.result?['privateRead'], isTrue);
  });
}

