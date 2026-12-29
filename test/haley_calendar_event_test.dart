// New events open the Calendar app's own new-event screen, filled in; the owner taps Save.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_calendar.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_undo.dart';

/// Keeps the way back of the last thing done.
class _Kept extends HaleyUndo {
  Future<Undone> Function()? back;
  @override
  void did(Future<Undone> Function() back, {String? kind}) => this.back = back;
}

void main() {
  final now = DateTime(2026, 12, 9, 8, 0); // a Wednesday
  ({String title, DateTime start, bool allDay, String said, String? calendar})? ev(String t) => HaleyStandardCommands.calendarEvent(t, now);

  test('day, time and title from ordinary wording', () {
    final a = ev('add an event tomorrow at 3 pm called dentist')!;
    expect(a.title, 'Dentist');
    expect(a.start, DateTime(2026, 12, 10, 15));
    expect(a.allDay, isFalse);
    final b = ev('schedule a meeting with sam on friday at 2')!;
    expect(b.title, 'Meeting with sam');
    expect(b.start, DateTime(2026, 12, 11, 14));
    final c = ev('put dentist on my calendar for december 12 at 10 am')!;
    expect(c.title, 'Dentist');
    expect(c.start, DateTime(2026, 12, 12, 10));
    final d = ev('add an appointment on wednesday')!;
    expect(d.start, DateTime(2026, 12, 16));
    expect(d.allDay, isTrue);
    expect(ev('add milk to my shopping list'), isNull);
    expect(ev('add an event on january 40'), isNull); // no such day: not taken as an event
  });

  test('straight into the calendar: added, moved, removed, with no app opened (owner, Dec 12)', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final calls = <String>[];
    String? refuse;
    var may = true;
    const channel = MethodChannel('haley/calendar');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      if (const {'add', 'move', 'remove'}.contains(c.method)) {
        if (refuse != null) throw PlatformException(code: refuse);
        calls.add('${c.method} ${c.arguments}');
      }
      return switch (c.method) {
        'mayWrite' => may, 'granted' => true, 'add' => 9, 'move' || 'remove' => <String, Object?>{},
        'calendars' => [{'id': 3, 'name': 'Home', 'account': 'a', 'primary': true}, {'id': 5, 'name': 'Family', 'account': 'a', 'primary': false}],
        'events' => [
            {'id': 42, 'title': 'Dentist', 'begin': DateTime(2026, 12, 10, 15).millisecondsSinceEpoch, 'end': DateTime(2026, 12, 10, 15, 30).millisecondsSinceEpoch, 'allDay': false},
            {'id': 43, 'title': 'Dentist', 'begin': DateTime(2026, 12, 14, 9).millisecondsSinceEpoch, 'end': DateTime(2026, 12, 14, 10).millisecondsSinceEpoch, 'allDay': false},
          ],
        _ => null,
      };
    });
    final kept = _Kept(), before = HaleyUndo.instance;
    HaleyUndo.instance = kept;
    addTearDown(() => HaleyUndo.instance = before);
    final opened = <IntentSpec>[];
    final std = HaleyStandardCommands(launch: (s) async { opened.add(s); return true; }, clock: () => now, calendar: HaleyCalendar(now: () => now));
    Future<String> say(String t) async { calls.clear(); opened.clear(); return (await std.answer(t))!.spoken; }
    int at(int day, int hour, [int minute = 0]) => DateTime(2026, 12, day, hour, minute).millisecondsSinceEpoch;

    expect(await say('add an event tomorrow at 3 pm called dentist'), startsWith('Added Dentist, tomorrow at 3 PM, to the Home calendar'));
    expect(calls.single, 'add ${{'calendar': 3, 'title': 'Dentist', 'allDay': false, 'begin': at(10, 15), 'end': at(10, 16), 'remind': 30}}');
    expect(await say('add lunch to my family calendar on friday'), contains('to the Family calendar'));
    expect(calls.single, 'add ${{'calendar': 5, 'title': 'Lunch', 'allDay': true,
        'begin': DateTime.utc(2026, 12, 11).millisecondsSinceEpoch, 'end': DateTime.utc(2026, 12, 12).millisecondsSinceEpoch}}');
    expect(await say('add lunch to my work calendar on friday'), contains('could not find a calendar called work'));

    expect(await say('move my dentist appointment to friday'), contains('to Friday December 11 at 3 PM'));
    expect(calls.single, 'move ${{'id': 42, 'allDay': false, 'begin': at(11, 15), 'end': at(11, 15, 30)}}');
    // Taken back only from where she left it: moved by the owner since, nothing is written at all.
    calls.clear();
    await kept.back!();
    expect(calls.single, 'move ${{'id': 42, 'allDay': false, 'begin': at(10, 15), 'end': at(10, 15, 30), 'from': at(11, 15)}}');
    expect(await say('move my dentist appointment to 5 pm'), contains('to Thursday December 10 at 5 PM'));
    expect(await say('move dentist on my calendar to friday at 4'), contains('to Friday December 11 at 4 PM'));
    expect(await say('move my dentist appointment'), startsWith('Say when to move Dentist to.'));
    expect(calls, isEmpty);

    expect(await say('delete dentist from my calendar'), contains('Thursday December 10 at 3 PM, off your calendar'));
    expect(calls.single, 'remove ${{'id': 42}}');
    expect(await say('cancel my dentist appointment on monday'), contains('December 14'));
    expect(calls.single, 'remove ${{'id': 43}}');
    expect(opened, isEmpty);

    // A repeating event, or no permission: the Calendar app, as before.
    refuse = 'SERIES';
    expect(await say('delete dentist from my calendar'), contains('Tap Delete'));
    expect(opened.single.data, endsWith('/42'));
    may = false;
    expect(await say('add an event tomorrow at 3 pm called dentist'), contains('tap Save'));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test('the Calendar app gets an insert request; nothing is claimed as saved', () async {
    IntentSpec? sent;
    final std = HaleyStandardCommands(launch: (s) async {
      sent = s;
      return true;
    }, clock: () => now);
    expect(std.wants('Add an event tomorrow at 3 pm called dentist.'), isTrue);
    final r = await std.answer('add an event tomorrow at 3 pm called dentist');
    expect(sent!.action, 'android.intent.action.INSERT');
    expect(sent!.extras['title'], 'Dentist');
    expect(sent!.extras['beginTime'], DateTime(2026, 12, 10, 15).millisecondsSinceEpoch);
    expect(r!.spoken, contains('tap Save'));
  });

  test('move or cancel an event: it opens in the Calendar app, nothing changes here', () async {
    final sent = <IntentSpec>[];
    final asked = <String>[];
    final std = HaleyStandardCommands(
        launch: (s) async {
          sent.add(s);
          return true;
        },
        findEvent: (name) async {
          asked.add(name);
          return name == 'dentist'
              ? (id: 42, title: 'Dentist', begin: DateTime(2026, 12, 10, 15), allDay: false, error: null)
              : (id: null, title: '', begin: null, allDay: false, error: 'I could not find "$name" on your calendar in the next two months. Nothing was changed.');
        });
    final r = await std.answer('move my dentist appointment to friday');
    expect(asked.last, 'dentist');
    expect(sent.last.data, 'content://com.android.calendar/events/42');
    expect(r!.spoken, contains('Tap Edit'));
    expect((await std.answer('cancel the team meeting'))!.spoken, contains('could not find "team"'));
    expect((await std.answer('delete the event called dentist'))!.spoken, contains('Tap Delete'));
  });
}
