import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

// Brief testing rule: a finished use starts from the spoken request, through
// both ways in, and ends at the result (the alert list on the phone side).
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('step reset uses the same native action from the app and wake card', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var calls = 0;
    h.answers['haley/sensor_record.restartSensorReading'] = (args) {
      calls++;
      expect(args, {'key': 'steps_total', 'source': '', 'erase': false});
      return 'restarted';
    };
    await h.screen('Reset my step counter');
    expect(h.spoken, contains('reset to zero'));
    expect(calls, 1);
    final card = await h.card('Reset my step counter');
    expect(card, isNot('talk'));
    expect(calls, 2);
  });

  test('paired sensor, camera and sound alerts reach the same native list', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var alerts = <Object?>[];
    h.answers['haley/sensor_record.alerts'] = (_) => alerts;
    h.answers['haley/sensor_record.setAlerts'] = (a) {
      alerts = ((a as Map)['list'] as List).cast<Object?>();
      return true;
    };
    h.answers['haley/sensor_record.mayAlert'] = (_) => true;
    h.answers['haley/sensor_record.status'] = (_) => {'nearby_radios': true, 'sound_events': true, 'motion': true, 'battery': true, 'environment': true};
    h.answers['haley/sensor_record.capabilities'] = (a) => {
          for (final n in ((a as Map)['needs'] as List? ?? const [])) '$n': {'has': true},
        };
    for (final (words, key) in [
      ('tell me when bluetooth heart rate is over 120', 'gatt_bpm'),
      ('tell me when camera pulse is over 120', 'camera_bpm'),
      ('tell me when you hear a doorbell', 'sound_doorbell'),
    ]) {
      for (final card in [false,true]) {
        alerts = [];
        if (card) { await h.card(words); } else { await h.screen(words); }
        expect(alerts, hasLength(1), reason: '$words on card=$card: ' + h.spoken);
        expect((alerts.single as Map)['key'], key);
      }
    }
  });

  test('turn on washer done, by voice on her screen and on the wake card', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var alerts = <Object?>[];
    h.answers['haley/sensor_record.alerts'] = (_) => alerts;
    h.answers['haley/sensor_record.setAlerts'] = (a) {
      alerts = ((a as Map)['list'] as List).cast<Object?>();
      return true;
    };
    h.answers['haley/sensor_record.mayAlert'] = (_) => true;
    h.answers['haley/sensor_record.status'] = (_) => {'motion': true, 'battery': true, 'environment': true};
    h.answers['haley/sensor_record.capabilities'] = (a) => {
          for (final n in ((a as Map)['needs'] as List? ?? const [])) '$n': {'has': true},
        };
    final onScreen = await h.screen('turn on washer done');
    expect(onScreen, isNot('talk'), reason: 'the screen route took it');
    expect(h.spoken, contains('Washer done'));
    final onCard = await h.card('turn on washer done');
    expect(onCard, isNot('talk'), reason: 'the card route took it: $onCard');
  });
}
