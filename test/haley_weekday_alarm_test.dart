import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HaleyStandardCommands clock;
  late List<IntentSpec> actions;
  setUp(() {
    actions = [];
    clock = HaleyStandardCommands(
      clock: () => DateTime(2026, 12, 7, 8), // Monday, 8 AM.
      clockLaunch: (action) async { actions.add(action); return 'handedOff'; },
    );
  });

  test('named repeat days and exclusions use the exact Clock list', () async {
    var reply = await clock.answer('set an alarm for 6:45 AM on Wednesdays');
    expect(reply?.spoken, contains('every Wednesday'));
    expect(actions.single.extras['android.intent.extra.alarm.DAYS'], [4]);
    actions.clear();
    reply = await clock.answer('set an alarm at 7 AM every Monday and Wednesday');
    expect(reply?.spoken, contains('every Monday and Wednesday'));
    expect(reply?.spoken, isNot(contains('weekends')));
    expect(actions.single.extras['android.intent.extra.alarm.DAYS'], [2, 4]);
    actions.clear();
    await clock.answer('set an alarm at 6 AM every workday except Friday');
    expect(actions.single.extras['android.intent.extra.alarm.DAYS'], [2, 3, 4, 5]);
  });

  test('one-time weekday is never encoded as recurring', () async {
    final today = await clock.answer('set an alarm for 9 AM Monday');
    expect(today?.spoken, contains('Monday (one time)'));
    expect(actions.single.action, 'android.intent.action.SET_ALARM');
    expect(actions.single.extras.containsKey('android.intent.extra.alarm.DAYS'), false);
    actions.clear();
    final tomorrow = await clock.answer('wake me up at half past seven on Tuesday morning');
    expect(tomorrow?.spoken, contains('7:30 AM on Tuesday (one time)'));
    expect(actions.single.extras.containsKey('android.intent.extra.alarm.DAYS'), false);
  });

  test('with no ring of her own, a date the Clock cannot take opens only the alarm list', () async {
    for (final phrase in [
      'set an alarm for 7 AM Friday',
      'set an alarm for 9 AM next Monday',
      'set an alarm for 7 AM for Friday',
      'set an alarm for 7 on alternating Saturdays',
      'set an alarm at 4 PM on the first of the month',
      'what alarms do I have on weekends?',
      'show my Tuesday alarms',
      "Don't set an alarm for Friday; show me what is already set",
      'move my Monday alarm from 7 AM to 7:30 AM',
      'cancel the 7 AM Monday alarm, not the Tuesday one',
    ]) {
      final result = await clock.answer(phrase);
      expect(result?.spoken, contains('No alarm was changed.'), reason: phrase);
      expect(actions.last.action, 'android.intent.action.SHOW_ALARMS', reason: phrase);
      expect(actions.last.extras, isEmpty, reason: phrase);
    }
    expect(actions, hasLength(10));
  });
}
