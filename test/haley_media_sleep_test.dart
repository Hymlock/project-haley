import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_media_control.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('sleep wording does not consume normal pause or countdowns', () {
    expect(HaleyMediaControl.parse('stop playing')?.action, 'pause');
    expect(HaleyMediaControl.parse('set a timer for 20 minutes'), isNull);
    expect(HaleyMediaControl.parse('stop playing in twenty minutes')?.ms, 1200000);
    expect(HaleyMediaControl.parse('set a sleep timer for one hour')?.ms, 3600000);
    expect(HaleyMediaControl(locked: true).wants('stop playing in twenty minutes'), isFalse);
    expect(HaleyMediaControl(locked: true).wants('cancel the sleep timer'), isFalse);
  });

  test('typed and wake turns schedule the pause path, not timer ringing or immediate pause', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    answererForTest = null;
    h.installHandlers();
    final calls = <Object?>[];
    h.answers['haley/media.setSleepTimer'] = (args) {
      calls.add(args);
      return {'status': 'SCHEDULED', 'app': 'Test Player'};
    };
    h.answers['haley/media.cancelSleepTimer'] = (args) {
      calls.add('cancel');
      return {'status': 'CANCELED'};
    };

    await h.screen('set a sleep timer for 30 minutes');
    expect(h.spoken, contains('Test Player'), reason: h.trace.toString());
    expect(h.trace.where((x) => x.startsWith('haley/media.')),
        ['haley/media.setSleepTimer']);
    await h.card('stop playing in 20 minutes');
    expect(h.spoken, contains('20 minutes'), reason: h.trace.toString());
    expect(h.trace.where((x) => x.startsWith('haley/media.')),
        ['haley/media.setSleepTimer']);
    await h.card('cancel the sleep timer');
    expect(h.spoken, 'Media sleep timer canceled.');
    await h.card('stop playing in 20 minutes', unlocked: false);
    expect(h.trace.where((x) => x.startsWith('haley/media.')), isEmpty);
    expect(calls, [{'ms': 1800000}, {'ms': 1200000}, 'cancel']);
  });

  test('no fallback alarm when Android refuses and no write for invalid duration', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    answererForTest = null;
    h.installHandlers();
    h.answers['haley/media.setSleepTimer'] = (_) => {'status': 'NEEDS_EXACT_ALARM'};
    await h.card('set a sleep timer for 30 minutes');
    expect(h.spoken, contains('did not set'));
    expect(h.trace.where((x) => x.startsWith('haley/media.')), ['haley/media.setSleepTimer']);
    await h.screen('stop playing in 25 hours');
    expect(h.spoken, contains('24 hours'));
    expect(h.trace.where((x) => x.startsWith('haley/media.')), isEmpty);
  });
}
