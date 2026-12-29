import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  final now = DateTime(2026, 12, 6, 22, 40);
  String? at(String s) {
    final a = HaleyStandardCommands.parseAlarm(s, now);
    return a == null ? null : '${HaleyStandardCommands.clockTime(a.hour, a.minute)}${a.days.isEmpty ? '' : ' ${a.days.length}'}';
  }

  test('alarm phrasings', () {
    expect(at('set an alarm for 7 am'), '7 AM');
    expect(at('set an alarm for 7 a.m'), '7 AM');
    expect(at('wake me up at 6:30'), '6:30 AM');
    expect(at('set an alarm for 7 every weekday'), '7 AM 5');
    expect(at('seven am alarm'), '7 AM');
    expect(at('set an alarm for six thirty pm'), '6:30 PM');
    expect(at('set alarm for 12 am'), '12 AM');
    expect(at('wake me up in 30 minutes'), '11:10 PM');
    expect(at('set a timer for 5 minutes'), isNull);
    expect(at('what alarms do i have'), isNull);
  });

  test('sets it through the Clock app', () async {
    IntentSpec? sent;
    final c = HaleyStandardCommands(launch: (s) async { sent = s; return true; }, clock: () => now);
    expect((await c.answer('please set an alarm for six'))!.spoken, matches(RegExp(r'^I asked the Clock app to set an alarm for 6 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    expect(sent!.action, 'android.intent.action.SET_ALARM');
    expect(sent!.extras['android.intent.extra.alarm.HOUR'], 6);
    expect((await c.answer('um set a timer for ten minutes'))!.spoken, contains('10 minutes'));
  });
}
