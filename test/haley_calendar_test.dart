import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_calendar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/calendar-test');
  final now = DateTime(2026, 12, 6, 19); // a Sunday
  Map<Object?, Object?>? asked;
  var granted = true;
  List<Map<String, Object?>>? events = const [];

  setUp(() {
    asked = null;
    granted = true;
    events = const [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'granted') return granted;
      asked = call.arguments as Map<Object?, Object?>;
      return events;
    });
  });

  HaleyCalendar cal({bool allow = false}) => HaleyCalendar(channel: channel, now: () => now, ask: () async => allow);

  test('calendar permission commands cannot be confused with opening or reading the calendar', () {
    for (final text in ['turn on my calendar', 'activate my calendar',
      'open calendar permissions', 'could you show me calendar access?', 'please enable calendar.']) {
      expect(HaleyCalendar.wantsPermissionSettings(text), isTrue, reason: text);
      expect(HaleyCalendar.opensApp(text), isFalse);
    }
    for (final text in ['open my calendar', 'open Google Calendar',
      'is calendar access on?', 'turn on my calendar and text Pat', 'calendar permissions for Gmail']) {
      expect(HaleyCalendar.wantsPermissionSettings(text), isFalse, reason: text);
    }
  });

  test('explicit permission command opens fixed app settings once, and never grants or reads events', () async {
    const settings = MethodChannel('com.local.haley/permission_setup');
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final opens = <Object?>[];
    var reply = 'appInfo';
    bus.setMockMethodCallHandler(settings, (call) async {
      expect(call.method, 'open');
      opens.add(call.arguments);
      return reply;
    });
    addTearDown(() => bus.setMockMethodCallHandler(settings, null));
    expect(await cal().openPermissionSettings(), HaleyCalendar.permissionOpening);
    granted = false;
    expect(await cal().openPermissionSettings(), HaleyCalendar.permissionOpening);
    expect(opens, ['calendar', 'calendar']);
    reply = 'none';
    expect(await cal().openPermissionSettings(), HaleyCalendar.permissionInstructions);
    expect(asked, isNull);
  });

  test('the words pick the days', () {
    final c = cal();
    expect(c.range('what is on my calendar').from, DateTime(2026, 12, 6));
    expect(c.range('what is on my calendar tomorrow').from, DateTime(2026, 12, 7));
    expect(c.range('do I have anything on friday').from, DateTime(2026, 12, 11));
    expect(c.range('what is on my calendar this week').days, 7);
    expect(c.range('my schedule next week').from, DateTime(2026, 12, 7));
    // Any date, said the usual ways (owner, Dec 7: "pretty normal assistant phrases").
    expect(c.range("what's on my calendar for tomorrow").from, DateTime(2026, 12, 7));
    expect(c.range('am I free on December 12th').from, DateTime(2026, 12, 12));
    expect(c.range('what do I have on dec 24').from, DateTime(2026, 12, 24));
    expect(c.range('anything on the 15th of january').from, DateTime(2027, 1, 15));
    expect(c.range('what is on my calendar on the 3rd').from, DateTime(2027, 1, 3));
    expect(c.range('my calendar on 12/20').from, DateTime(2026, 12, 20));
    expect(c.range('what do I have in 3 days').from, DateTime(2026, 12, 9));
    expect(c.range('what do I have in three days').from, DateTime(2026, 12, 9));
    expect(c.range('my calendar for the next 10 days').days, 10);
    expect(c.range('what was on my calendar yesterday').from, DateTime(2026, 12, 5));
    expect(c.range('my calendar next month').from, DateTime(2027, 1, 1));
    expect(c.range('am I free on December 12th').name, 'On Saturday, December 12');
    expect(c.range('my calendar on february 30').from, DateTime(2026, 12, 6), reason: 'no such day: today');
    // Month lengths come from the calendar, not 24-hour steps.
    expect(c.range('my calendar next month').days, 31);
    final march = HaleyCalendar(channel: channel, now: () => DateTime(2027, 2, 20, 9), ask: () async => false);
    expect(march.range('my calendar next month').days, 31, reason: 'March spans the clock change');
    expect(march.range('the rest of this month').days, 9);
  });

  test('calendar questions without the word calendar, and opening the app', () {
    for (final q in ['what do I have on Friday', 'am I free on December 12', 'do I have anything tomorrow',
        'anything planned this weekend', 'am I busy tonight', "what's planned for tomorrow"]) {
      expect(HaleyCalendar.asksAboutDay(q), isTrue, reason: q);
    }
    for (final q in ['what do I have to do to fix a flat', 'am I free to go', 'what is the capital of France']) {
      expect(HaleyCalendar.asksAboutDay(q), isFalse, reason: q);
    }
    for (final q in ['open my calendar', 'Open my calendar.', 'launch the calendar app', 'pull up my calendar', 'please open google calendar',
        'Haley, open my calendar', 'can you open up my calendar please', 'show me my calendar', 'take me to my calendar',
        'I want to see my calendar', 'open the calendar for me', 'hey haley show my calendar', 'go ahead and open calendar now']) {
      expect(HaleyCalendar.opensApp(q), isTrue, reason: q);
    }
    for (final q in ['my calendar', "open Haley's calendar", "what's on my calendar tomorrow", 'show me calendar access', 'check my calendar for Friday', 'open my calendar settings']) {
      expect(HaleyCalendar.opensApp(q), isFalse, reason: q);
    }
  });

  test('"open Google Calendar" names that app; "open my calendar" is the default one', () {
    for (final q in ['open Google Calendar', 'please open google calendar', 'launch the google calendar app', 'Open my Google calendar.']) {
      expect(HaleyCalendar.opensGoogle(q), isTrue, reason: q);
    }
    for (final q in ['open my calendar', 'launch the calendar app', 'open google', "what's on my google calendar"]) {
      expect(HaleyCalendar.opensGoogle(q), isFalse, reason: q);
    }
  });

  test('events are read for that day and said with their times', () async {
    events = [
      {'title': 'Dentist', 'begin': DateTime(2026, 12, 7, 9, 30).millisecondsSinceEpoch, 'end': 0, 'allDay': false, 'where': 'Main Street'},
      {'title': 'Feed delivery', 'begin': DateTime(2026, 12, 7).millisecondsSinceEpoch, 'end': 0, 'allDay': true, 'where': ''},
    ];
    final said = await cal().answer('what is on my calendar tomorrow');
    expect(asked!['from'], DateTime(2026, 12, 7).millisecondsSinceEpoch);
    expect(said, 'Tomorrow you have 2 things: Dentist, at 9:30 AM, at Main Street. Feed delivery, all day.');
    events = const [];
    expect(await cal().answer('what is on my calendar today'), 'Today your calendar is clear.');
  });

  test('a null or malformed provider reply is not an empty calendar', () async {
    events = null;
    expect(await cal().answer('what is on my calendar today'), contains('could not read'));
    events = [{'title': 'Missing time'}];
    expect(await cal().answer('what is on my calendar today'), contains('could not read'));
  });

  test('all-day events use the Android calendar day, not the local shifted instant', () async {
    events = [{
      'title': 'All-day example', 'begin': DateTime.utc(2026, 12, 7).millisecondsSinceEpoch,
      'allDay': true,
    }];
    expect(await cal().answer('what is on my calendar for the next 3 days'), contains('Monday all day'));
  });

  test('without the permission nothing is read and she says how to allow it', () async {
    granted = false;
    final said = await cal().answer('what is on my calendar');
    expect(asked, isNull);
    expect(said, contains('Calendar access is off'));
  });
}
