import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_calendar.dart';

/// "When is X" questions find the event by its name on the whole coming year, whatever the
/// wording (owner, Dec 30: "when is my next payday" read out today's events instead).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/calendar-when-test');
  final now = DateTime(2026, 12, 30, 17); // a Wednesday
  Map<Object?, Object?>? asked;
  int allDay(int y, int m, int d) => DateTime.utc(y, m, d).millisecondsSinceEpoch;
  int at(int y, int m, int d, int h) => DateTime(y, m, d, h).millisecondsSinceEpoch;
  final events = [
    {'id': 1, 'title': 'Audible.com', 'begin': allDay(2026, 12, 30), 'allDay': true},
    {'id': 2, 'title': 'Pay Day', 'begin': allDay(2027, 1, 8), 'allDay': true},
    {'id': 3, 'title': "Gabe's Birthday", 'begin': allDay(2027, 1, 6), 'allDay': true},
    {'id': 4, 'title': 'Mortgage Payment (Autopay)', 'begin': allDay(2027, 1, 6), 'allDay': true},
    {'id': 5, 'title': 'Pay Day', 'begin': allDay(2027, 1, 22), 'allDay': true},
    {'id': 6, 'title': 'Dentist', 'begin': at(2027, 3, 3, 14), 'allDay': false},
    {'id': 7, 'title': 'Audible.com', 'begin': allDay(2027, 1, 30), 'allDay': true},
  ];
  setUp(() {
    asked = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'granted') return true;
      asked = call.arguments as Map<Object?, Object?>;
      return events;
    });
  });
  HaleyCalendar cal() => HaleyCalendar(channel: channel, now: () => now, ask: () async => false);

  test('many wordings name the thing to find, and day questions stay day questions', () {
    final things = {
      'when is my next payday on my calendar': 'payday',
      "When's my next pay day?": 'pay day',
      'when do I get paid': 'paid',
      'what day is my mortgage payment': 'mortgage payment',
      "when is Gabe's birthday on my calendar": "gabe's birthday",
      'how many days until my dentist appointment': 'dentist appointment',
      'find the dentist on my calendar': 'dentist',
      'is my dentist appointment on my calendar': 'dentist appointment',
      'what time is my dentist appointment': 'dentist appointment',
      'when is my next Audible charge': 'audible charge',
    };
    things.forEach((said, name) {
      final w = HaleyCalendar.whenAsked(said);
      expect(w?.name, name, reason: said);
      expect(w?.mine, isTrue, reason: said);
    });
    for (final said in ['when is tomorrow', 'what do I have tomorrow', "what's on my calendar next week",
      'find my keys', 'is it raining', 'open my calendar']) {
      expect(HaleyCalendar.whenAsked(said), isNull, reason: said);
    }
    expect(HaleyCalendar.whenAsked('when is the next full moon')?.mine, isFalse);
  });

  test('owner questions about their own events go to the calendar route', () {
    for (final said in ['when is my next payday', 'when is my next Audible charge', 'when do I pay my mortgage',
      'what day is my mortgage payment']) {
      expect(JarvisIntent.fallback(said).type, JarvisIntentType.calendar, reason: said);
    }
  });

  test('the next one is found by name over the whole year, spacing and plurals aside', () async {
    final c = cal();
    final pay = await c.answer('when is my next payday on my calendar');
    expect(pay, startsWith('Your next Pay Day is Friday January 8, all day (in 9 days).'));
    expect(pay, contains('After that, Friday January 22'));
    // The year is read in stretches the phone allows (haley_calendar_contract_test); the last one ends a year out.
    expect((asked!['to'] as int) - DateTime(2026, 12, 30).millisecondsSinceEpoch, greaterThan(const Duration(days: 360).inMilliseconds));
    expect(await c.answer('what time is my dentist appointment'), contains('Wednesday March 3 at 2 PM'));
    expect(await c.answer("when is Gabe's birthday"), contains('Wednesday January 6'));
    expect(await c.answer('when is my next Audible charge'),
        'I did not find "audible charge" on your calendar. The closest is Audible.com, Wednesday December 30, all day (today).');
    expect(await c.answer('when is my vacation'), 'I did not find "vacation" on your calendar in the next 12 months.');
  });

  test('day questions are unchanged', () async {
    expect(await cal().answer("what's on my calendar today"), startsWith('Today you have'));
  });
  test('alarms, timers and the sky are not calendar questions', () {
    for (final q in ['when is my alarm', 'when is my alarm set for', 'when is my alarm going off', 'when does my timer go off', 'when is sunset', 'when is high tide']) {
      expect(HaleyCalendar.whenAsked(q), isNull, reason: q);
    }
    expect(HaleyCalendar.whenAsked('when is my next payday')?.mine, isTrue);
  });
}
