import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_calendar.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner, Dec 12: "You should be using the clock that I use regularly. It has my alarms already set in it."
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> launched;
  late List<String> pressed;
  late ClockRows Function(bool on, int? hour, int? minute, String? label) rows;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    launched = [];
    pressed = [];
    HaleyNameMatch.instance.clear();
  });

  HaleyStandardCommands make({DateTime? next, List<({String label, String package})> choice = const []}) => HaleyStandardCommands(
        launch: (s) async { launched.add(s.action.split('.').last); return true; },
        nextAlarm: () async => (at: next, mine: false),
        alarmSwitch: ({required on, hour, minute, label, words}) async {
          pressed.add('$on $hour:$minute $label${words == null ? '' : ' $words'}');
          return rows(on, hour, minute, label);
        },
        clockChoice: ({again = false}) async => choice,
        clock: () => DateTime(2026, 12, 12, 15),
      );

  test('a Clock that only opens its list has the switch pressed, and says which alarm stays off', () async {
    rows = (on, h, m, l) => (state: 'done', rows: [(hour: 5, minute: 30, words: 'work Mon to Fri')]);
    final c = make(next: DateTime(2026, 12, 14, 5, 30));
    expect((await c.answer('cancel my alarm'))?.spoken, 'I turned off your 5:30 AM alarm, work Mon to Fri.');
    expect((await c.answer('turn off my 5:30 am alarm'))?.spoken, startsWith('I turned off your 5:30 AM alarm'));
    expect(pressed, ['false 5:30 null', 'false 5:30 null']);
    expect((await c.answer('delete my 5:30 am alarm'))?.spoken, 'I turned off your 5:30 AM alarm, work Mon to Fri. It stays in your list, switched off.');
  });

  test('a repeating alarm that is moved keeps its days and its name, and the old one is off', () async {
    for (final (words, days, label) in [
      ('Haley alarm Mon, Tue, Wed, Thu, Fri', [2, 3, 4, 5, 6], null), ('water the plants Sunday', [1], 'water the plants'),
      ('work Mon to Fri', [2, 3, 4, 5, 6], 'work'), ('Fri - Mon', [1, 2, 6, 7], null), ('pills Every day', [1, 2, 3, 4, 5, 6, 7], 'pills'),
      ('Tomorrow', <int>[], null), ('Friday gym Mon, Wed', [2, 4], 'Friday gym'), ('Weekdays', [2, 3, 4, 5, 6], null),
    ]) {
      final r = HaleyStandardCommands.alarmRow(words);
      expect(r.days, days, reason: words);
      expect(r.label, label, reason: words);
    }
    final sent = <IntentSpec>[];
    HaleyStandardCommands c(ClockRows Function(bool on) rows) => HaleyStandardCommands(
          launch: (s) async { sent.add(s); return true; },
          nextAlarm: () async => (at: DateTime(2026, 12, 14, 6, 30), mine: false),
          alarmSwitch: ({required on, hour, minute, label, words}) async => rows(on),
          clockChoice: ({again = false}) async => const [],
          clock: () => DateTime(2026, 12, 12, 15),
        );
    for (final said in ['change my 6 30 alarm to 7', 'change my weekday 6:30 alarm to 7']) {
      sent.clear();
      final r = await c((on) => (state: 'done', rows: [(hour: 6, minute: 30, words: 'work Mon, Tue, Wed, Thu, Fri')])).answer(said);
      expect(r?.spoken, allOf(contains('7 AM on weekdays'), endsWith('The 6:30 AM one is off.')), reason: said);
      expect(sent.last.extras['android.intent.extra.alarm.DAYS'], [2, 3, 4, 5, 6], reason: said);
      expect(sent.last.extras['android.intent.extra.alarm.MESSAGE'], 'work', reason: said);
    }
    final unseen = await c((on) => (state: 'noScreen', rows: const [])).answer('change my 6 30 alarm to 7');
    expect(unseen?.spoken, contains('still on, and I could not see whether it repeats'));
  });

  test('what did not happen is never said to have', () async {
    final c = make(next: DateTime(2026, 12, 14, 5, 30));
    for (final (state, words) in [('quiet', 'did not turn your 5:30 AM alarm off'), ('already', 'already off'), ('missing', 'There is no 5:30 AM alarm'),
        ('stuck', 'could not switch'), ('noScreen', 'only opened its list')]) {
      rows = (on, h, m, l) => (state: state, rows: const []);
      expect((await c.answer('turn off my 5:30 am alarm'))?.spoken, contains(words), reason: state);
    }
    rows = (on, h, m, l) => (state: 'quiet', rows: const []);
    expect((await make().answer('turn off my 5:30 am alarm'))?.spoken, startsWith('I asked the Clock app'));
    expect((await make().answer('cancel my alarm'))?.spoken, 'You have no alarm set.');
  });

  test('a Clock that deletes the alarm it turns off has done it', () async {
    DateTime? next = DateTime(2026, 12, 13, 5, 30);
    rows = (on, h, m, l) { next = null; return (state: 'missing', rows: const []); };
    final c = HaleyStandardCommands(
      launch: (s) async => true,
      nextAlarm: () async => (at: next, mine: false),
      alarmSwitch: ({required on, hour, minute, label, words}) async => rows(on, hour, minute, label),
      clockChoice: ({again = false}) async => const [],
      clock: () => DateTime(2026, 12, 12, 15),
    );
    expect((await c.answer('turn off my 5:30 am alarm'))?.spoken, 'I asked the Clock app to turn off your 5:30 AM alarm.');
  });

  test('undo of a new alarm is done only when that can be seen', () async {
    final left = <Object?>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    HaleyUndo.instance = HaleyUndo();
    messenger.setMockMethodCallHandler(const MethodChannel('haley/undo'), (call) async {
      if (call.method == 'did') left.add((call.arguments as Map)['id']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('haley/undo'), null));
    DateTime? next;
    Future<Map> undo(String state, {required DateTime before, required DateTime? after}) async {
      left.clear();
      next = before;
      rows = (on, h, m, l) { next = after; return (state: state, rows: const []); };
      final c = HaleyStandardCommands(
        launch: (s) async => true,
        nextAlarm: () async => (at: next, mine: false),
        alarmSwitch: ({required on, hour, minute, label, words}) async => rows(on, hour, minute, label),
        clockChoice: ({again = false}) async => const [],
        clock: () => DateTime(2026, 12, 12, 15),
      );
      await c.answer('set an alarm for 5:30 am');
      expect(left, hasLength(1));
      Object? back;
      await messenger.handlePlatformMessage('haley/undo', const StandardMethodCodec().encodeMethodCall(MethodCall('reverse', left.single)),
          (data) => back = const StandardMethodCodec().decodeEnvelope(data!));
      return back! as Map;
    }

    final mine = DateTime(2026, 12, 13, 5, 30), earlier = DateTime(2026, 12, 13, 4);
    // Google's Clock deletes it: Android had it next, and no longer has.
    expect((await undo('missing', before: mine, after: null))['how'], 'done');
    expect((await undo('quiet', before: mine, after: null))['how'], 'done');
    // Another alarm rings first, so nothing is known of this one.
    for (final state in ['missing', 'quiet', 'stuck']) {
      expect((await undo(state, before: earlier, after: earlier))['how'], 'failed', reason: state);
    }
    expect((await undo('already', before: earlier, after: earlier))['how'], 'done');
    expect((await undo('missing', before: mine, after: mine))['how'], 'failed');
  });

  test('two Clock apps and nothing to tell: asked once, then the request goes on', () async {
    rows = (on, h, m, l) => (state: 'quiet', rows: const []);
    final c = make(choice: [(label: "Google's Clock", package: 'g'), (label: "Phone's own Clock", package: 'p')]);
    final ask = (await c.answer('set an alarm for 4:44 am'))?.spoken;
    expect(ask, "Which clock has your alarms? Did you mean Google's Clock or Phone's own Clock?");
    expect(launched, isEmpty);
    expect(await HaleyNameMatch.instance.reply("the phone's own clock"), isNotNull);
    // Another clock on request.
    for (final said in ['use my other clock', 'use google clock for my alarms', 'change which clock you use', 'switch to the phones own clock for alarms and timers']) {
      expect((await c.answer(said))?.spoken, startsWith('Which clock'), reason: said);
      HaleyNameMatch.instance.clear();
    }
    expect((await make().answer('use my other clock'))?.spoken, contains('one clock app'));
  });

  test('the clock is settled before an alarm is touched, and undo names the very row', () async {
    rows = (on, h, m, l) => (state: 'done', rows: [(hour: 5, minute: 30, words: 'Weekday')]);
    final two = make(choice: [(label: "Google's Clock", package: 'g'), (label: "Phone's own Clock", package: 'p')]);
    expect((await two.answer('turn off my 5:30 am alarm'))?.spoken, startsWith('Which clock'));
    expect((await two.answer('move my 5:30 am alarm to 6 am'))?.spoken, startsWith('Which clock'));
    expect(launched, isEmpty);
    expect(pressed, isEmpty);
    HaleyNameMatch.instance.clear();
    final left = <Object?>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    HaleyUndo.instance = HaleyUndo();
    messenger.setMockMethodCallHandler(const MethodChannel('haley/undo'), (call) async {
      if (call.method == 'did') left.add((call.arguments as Map)['id']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(const MethodChannel('haley/undo'), null));
    expect((await make().answer('turn off my 5:30 am alarm'))?.spoken, 'I turned off your 5:30 AM alarm, Weekday.');
    expect(left, hasLength(1));
    Object? back;
    await messenger.handlePlatformMessage('haley/undo', const StandardMethodCodec().encodeMethodCall(MethodCall('reverse', left.single)),
        (data) => back = const StandardMethodCodec().decodeEnvelope(data!));
    expect((back! as Map)['how'], 'done');
    expect(pressed.last, 'true 5:30 null Weekday');
  });

  test('asking after something she is making is read from her own jobs', () {
    for (final s in ['Are you still making my sound of a goat', 'is my picture done yet?', "how's my picture coming along", 'are you still working on the picture', 'Haley, is the song ready?', 'how long until my picture is done']) {
      expect(HaleyRuns.wantsQueue(s), isTrue, reason: s);
    }
    for (final s in ['make a sound of a goat', 'are you making dinner', 'is the picture on my wall crooked', 'what is in this picture']) {
      expect(HaleyRuns.wantsQueue(s), isFalse, reason: s);
    }
    expect(HaleyRuns.instance.voice('are you still making my sound of a goat'), 'I am not making a sound right now.');
  });

  test('what must not be forgotten is a to-do, or a reminder when a time is said', () async {
    rows = (on, h, m, l) => (state: 'quiet', rows: const []);
    final c = make();
    for (final s in ['I need to remember to buy dog food', "don't let me forget to buy dog food", "I can't forget to buy dog food", 'I have to remember to buy dog food']) {
      expect((await c.answer(s))?.spoken, 'I added "buy dog food" to your to-do list.', reason: s);
    }
    expect(launched, isEmpty);
    expect((await c.answer("don't let me forget to call mom at 5 pm"))?.spoken, contains('5 PM'));
    expect((await c.answer('I need to remember to check the oven in 20 minutes'))?.spoken, contains('20 minutes'));
    expect(launched, ['SET_ALARM', 'SET_TIMER']);
    for (final s in ['do you remember to whom I spoke', 'I need to remember the name of that song', 'remember that my dog is called Rex']) {
      expect((await c.answer(s))?.spoken ?? '', isNot(contains('to-do')), reason: s);
    }
  });

  test('open my clock is never a question between two, and a day asked about loosely is the calendar', () {
    for (final s in ['open my clock', 'pull up my clock', 'show me the clock', 'open the clock app']) {
      expect(HaleyStandardCommands.opensClock(s), isTrue, reason: s);
    }
    expect(HaleyStandardCommands.opensClock('open clock settings'), isFalse);
    for (final s in ["what's coming up for me tomorrow", 'whats happening this weekend', "what's going on on friday", 'what do i have coming up this week']) {
      expect(HaleyCalendar.asksAboutDay(s), isTrue, reason: s);
    }
    expect(HaleyCalendar.asksAboutDay("what's going on with this screen"), isFalse);
  });

  test('an alarm that is off is turned on by its time, and an app that turned one off itself is believed', () async {
    rows = (on, h, m, l) => on ? (state: 'done', rows: [(hour: 4, minute: 44, words: 'Once')]) : (state: 'already', rows: [(hour: 4, minute: 44, words: 'Once')]);
    final c = make(next: DateTime(2026, 12, 13, 5, 30));
    for (final said in ['turn on my 4:44 am alarm', 'turn my 4:44 am alarm back on', 'switch on the 4:44 am alarm']) {
      expect((await c.answer(said))?.spoken, 'Your 4:44 AM alarm is on, Once.', reason: said);
    }
    expect(pressed.toSet(), {'true 4:44 null'});
    expect((await c.answer('turn off my 4:44 am alarm'))?.spoken, 'Your 4:44 AM alarm is already off.');
    var asked = 0;
    final rung = HaleyStandardCommands(
      launch: (s) async => true,
      nextAlarm: () async => (at: asked++ <= 0 ? DateTime(2026, 12, 13, 4, 44) : null, mine: false),
      alarmSwitch: ({required on, hour, minute, label, words}) async => rows(on, hour, minute, label),
      clockChoice: ({again = false}) async => const [],
      clock: () => DateTime(2026, 12, 12, 15),
    );
    asked = -1; // the time of day is settled from the next alarm first
    expect((await rung.answer('turn off the 4:44 am alarm'))?.spoken, 'I turned off your 4:44 AM alarm, Once.');
    // Its switch moved, and an earlier alarm hides it from Android: she says what the clock shows.
    rows = (on, h, m, l) => (state: 'shown', rows: [(hour: 6, minute: 0, words: 'Once')]);
    expect((await c.answer('turn on my 6 am alarm'))?.spoken, 'Your clock now shows the 6 AM alarm on, Once.');
    expect((await c.answer('turn off my 6 am alarm'))?.spoken, 'Your clock now shows the 6 AM alarm off, Once.');
    expect((await c.answer('delete my 6 am alarm'))?.spoken, endsWith('off, Once. It stays in your list, switched off.'));
    rows = (on, h, m, l) => (state: 'missing', rows: const []);
    expect((await c.answer('turn on my 6 am alarm'))?.spoken, startsWith('There is no 6 AM alarm'));
    expect(c.wants('turn on alarm sounds in the rain video'), isFalse);
  });
}
