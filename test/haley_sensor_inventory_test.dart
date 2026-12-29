import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const ask = 'what sensors does my phone have';

  test('app and wake use this handset’s inventory without recording', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var enumerations = 0;
    h.answers['haley/sensor_record.sensors'] = (_) {
      enumerations++;
      return [
        {'type': 1, 'name': 'Synthetic motion'},
        {'type': 5, 'name': 'Synthetic brightness'},
        {'type': 19, 'name': 'Synthetic step chip'},
        {'type': 19, 'name': 'Duplicate step counter'},
      ];
    };
    for (final run in [h.screen, h.card]) {
      await run(ask);
      expect(h.spoken, contains('accelerometer'));
      expect(h.spoken, contains('light sensor'));
      expect(h.spoken, contains('step counter'));
      expect(h.spoken, isNot(contains('gyroscope')));
      expect(h.spoken, isNot(contains('Duplicate')));
      expect(h.asked, isEmpty);
      expect(h.trace.where((call) => call.startsWith('haley/sensor_record.')),
          ['haley/sensor_record.sensors']);
    }
    expect(enumerations, 2);
    await h.card(ask, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(enumerations, 2);
  });

  test('unavailable inventory is not described as absence of sensors', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/sensor_record.sensors'] = (_) => throw PlatformException(code: 'UNAVAILABLE');
    await h.screen(ask);
    expect(h.spoken, contains('could not read'));
    expect(h.asked, isEmpty);
  });
}
