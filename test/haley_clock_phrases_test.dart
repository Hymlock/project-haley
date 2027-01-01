// Timers, alarms and reminders said every way people say them (owner, Dec 12: "include military
// time and any other oddities"), and what the phone's Clock app is then asked for.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_timers.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Alerts implements HaleyTimerAlerts {
  final ringing = <int, HaleyTimer>{};
  @override
  Future<bool> start(HaleyTimer t) async {
    ringing[t.id] = t;
    return true;
  }

  @override
  Future<void> stop(int id) async => ringing.remove(id);
}

const _x = 'android.intent.extra.alarm.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Saturday, ten past two in the afternoon.
  var now = DateTime(2026, 12, 12, 14, 10);
  late List<IntentSpec> sent;
  late _Alerts alerts;
  late HaleyStandardCommands c;
  NextAlarm? next;
  var note = 'none';
  final pressed = <String>[];
  int? lastSetPress; // pressed.length when the newest timer went to Clock
  var clockWorks = true;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyTimers.known = false;
    now = DateTime(2026, 12, 12, 14, 10);
    sent = [];
    lastSetPress = null;
    next = null;
    note = 'none';
    clockWorks = true;
    pressed.clear();
    alerts = _Alerts();
    c = HaleyStandardCommands(
      launch: (s) async {
        sent.add(s);
        if (s.action.endsWith('SET_TIMER')) lastSetPress = pressed.length;
        return clockWorks;
      },
      clock: () => now,
      nextAlarm: () async => next,
      clockNote: (want, label) async {
        pressed.add(label == null ? want : '$want:$label');
        // A phone whose Clock shows its timer ('done'), never shows it ('none'), or cannot be seen ('off').
        if (want == 'look' || want == 'find') {
          // Clock counts the newest timer unless a cancel came after it was set.
          final counting = lastSetPress != null && lastSetPress! > pressed.lastIndexWhere((p) => p.startsWith('cancel'));
          return note == 'done' && counting ? 'here' : note == 'off' ? 'off' : 'none';
        }
        return note;
      },
      timers: HaleyTimers(alerts: alerts, clock: () => now),
    );
  });

  /// "7:30" or "7:30 2,4" with days, "7:30 gym" with a label; several joined by " + ".
  Future<String> alarm(String said) async {
    sent.clear();
    alerts.ringing.clear();
    final r = await c.answer(said);
    if (r == null) return 'nothing';
    String two(int n) => n.toString().padLeft(2, '0');
    final out = [
      for (final s in sent)
        if (s.action.endsWith('SET_ALARM'))
          [
            '${s.extras['${_x}HOUR']}:${two(s.extras['${_x}MINUTES'] as int)}',
            if (s.extras['${_x}DAYS'] != null) (s.extras['${_x}DAYS'] as List).join(','),
            if (s.extras['${_x}MESSAGE'] != 'Haley alarm' && s.extras['${_x}MESSAGE'] != 'Haley reminder') s.extras['${_x}MESSAGE'],
          ].join(' ')
        else
          s.action.split('.').last,
      for (final t in alerts.ringing.values)
        'own ${t.ends.month}/${t.ends.day} ${t.ends.hour}:${two(t.ends.minute)}${t.label == null ? '' : ' ${t.label}'}',
    ];
    return out.isEmpty ? 'said: ${r.spoken}' : out.join(' + ');
  }

  Future<void> all(Map<String, String> cases) async {
    final wrong = <String>[];
    for (final e in cases.entries) {
      final got = await alarm(e.key);
      if (got != e.value) wrong.add('"${e.key}" gave [$got], wanted [${e.value}]');
    }
    expect(wrong, isEmpty, reason: wrong.join('\n'));
  }

  test('plain times, with and without am and pm', () async {
    await all({
      'set an alarm for 7 am': '7:00',
      'Set an alarm for 7:30 a.m.': '7:30',
      'set an alarm for seven thirty in the morning': '7:30',
      'alarm at 6': '6:00',
      'wake me up at seven': '7:00',
      'wake me at 5 45': '5:45',
      'wake me up at quarter to six': '5:45',
      'can you wake me up at 6:15 please': '6:15',
      'I need to be up by 6': '6:00',
      'I want to get up at 5:30 tomorrow': '5:30',
      'get me up at eight oh five': '8:05',
      'set an alarm for 8 p.m.': '20:00',
      'set an alarm for 8 tonight': '20:00',
      'set an alarm for nine in the evening': '21:00',
      'set an alarm for 4 in the afternoon': '16:00',
      'set an alarm for 3': '15:00',
      'set an alarm for 2 in the morning': '2:00',
      'set an alarm for 2 at night': '2:00',
      "set an alarm for seven o'clock": '7:00',
      'set an alarm for 7 o clock pm': '19:00',
      'set alarm 730': '7:30',
      'set an alarm for 1145 pm': '23:45',
      'set an alarm for 7.30 pm': '19:30',
      'set an alarm for 12 am': '0:00',
      'set an alarm for 12 pm': '12:00',
      'set an alarm for twelve thirty am': '0:30',
      'set an alarm for noon': '12:00',
      'set an alarm for 12 noon': '12:00',
      'set an alarm for midnight': '0:00',
      'alarm, six forty five': '6:45',
      '7 am alarm': '7:00',
      'a six thirty alarm please': '6:30',
      'set a 6:30 alarm for tomorrow': '6:30',
      'hey haley, can you please set me an alarm for around 7 tomorrow morning': '7:00',
    });
  });

  test('quarter, half and minutes to or past', () async {
    await all({
      'set an alarm for quarter past seven': '7:15',
      'set an alarm for a quarter after 7 pm': '19:15',
      'set an alarm for half past six': '6:30',
      'set an alarm for half six': '6:30',
      'set an alarm for a quarter to eight in the evening': '19:45',
      'set an alarm for quarter of nine': '8:45',
      'set an alarm for ten to seven': '6:50',
      'set an alarm for 20 past 6 am': '6:20',
      'set an alarm for twenty five minutes past five': '5:25',
      'set an alarm for quarter to noon': '11:45',
      'set an alarm for five minutes to midnight': '23:55',
      'set an alarm for quarter 2 7': '6:45',
    });
  });

  test('before and after a time', () async {
    await all({
      'set an alarm 30 minutes before 8': '7:30',
      'set an alarm for 30 minutes before 8 am': '7:30',
      'wake me up half an hour before 7': '6:30',
      'wake me an hour and a half before 9 am': '7:30',
      'set an alarm for 10 minutes after noon': '12:10',
      'set an alarm fifteen minutes before midnight': '23:45',
      'set an alarm an hour before 12:30 pm': '11:30',
    });
  });

  test('military time', () async {
    await all({
      'set an alarm for eighteen hundred': '18:00',
      'set an alarm for eighteen hundred hours': '18:00',
      'set an alarm for oh six thirty': '6:30',
      'set an alarm for o six thirty hours': '6:30',
      'set an alarm for zero six hundred': '6:00',
      'set an alarm for oh six hundred hours': '6:00',
      'set an alarm for 0630': '6:30',
      'set an alarm for 0630 hours': '6:30',
      'set an alarm for 1830 hours': '18:30',
      'set an alarm for 1830': '18:30',
      'set an alarm for 18:30': '18:30',
      'wake me at eighteen thirty': '18:30',
      'set an alarm for twenty three hundred hours': '23:00',
      'set an alarm for twenty one forty five': '21:45',
      'set an alarm for twenty hundred': '20:00',
      'wake me up at zero five forty five': '5:45',
      'set an alarm for zero seven oh five': '7:05',
      'set an alarm for oh dark thirty': '0:30',
      'set an alarm for zero zero fifteen': '0:15',
      'set an alarm for 600 hours': '6:00',
      'set an alarm for 2400 hours': '0:00',
      'set an alarm for oh six thirty every weekday': '6:30 2,3,4,5,6',
    });
  });

  test('in a while', () async {
    await all({
      'set an alarm in 20 minutes': '14:30',
      'wake me up in an hour and a half': '15:40',
      'wake me in half an hour': '14:40',
      'set an alarm for two hours from now': '16:10',
      'alarm 45 minutes from now': '14:55',
      'wake me up in 1 hour 30': '15:40',
      'wake me up in three quarters of an hour': '14:55',
      'wake me up in 8 hours': '22:10',
    });
  });

  test('repeating days', () async {
    await all({
      'set an alarm for 7 every weekday': '7:00 2,3,4,5,6',
      'set an alarm for 6:45 on weekdays': '6:45 2,3,4,5,6',
      'every weekday at 6 am set an alarm': '6:00 2,3,4,5,6',
      'wake me up at 7 monday through friday': '7:00 2,3,4,5,6',
      'wake me up at 7 monday to thursday': '7:00 2,3,4,5',
      'set an alarm for 9 on weekends': '9:00 1,7',
      'set an alarm for 8 AM on the weekend': '8:00 1,7',
      'set an alarm every day at 8': '8:00 1,2,3,4,5,6,7',
      'set a daily alarm for 10 pm': '22:00 1,2,3,4,5,6,7',
      'wake me up at six thirty every morning': '6:30 1,2,3,4,5,6,7',
      'set an alarm for 10 every night': '22:00 1,2,3,4,5,6,7',
      'set an alarm for 7 am on tuesdays and thursdays': '7:00 3,5',
      'set an alarm at 7 AM every Monday and Wednesday': '7:00 2,4',
      'Set an alarm for 7 on Monday, Wednesday and Friday': '7:00 2,4,6',
      'every Tuesday an alarm at 7:15, please': '7:15 3',
      'set an alarm for 7 every day except sunday': '7:00 2,3,4,5,6,7',
      'set an alarm at 6 AM every workday except Friday': '6:00 2,3,4,5',
      'Set an alarm for every school day at 6:45 AM': '6:45 2,3,4,5,6',
      'set an alarm for 7 every day but not on weekends': '7:00 2,3,4,5,6',
    });
  });

  test('one day: the Clock app when it is its next time round, Haley herself for a later date', () async {
    await all({
      'set an alarm for 6:30 tomorrow': '6:30',
      'set an alarm for tomorrow at 7 am': '7:00',
      'tomorrow morning at 8 set an alarm': '8:00',
      'set an alarm for 9 am sunday': '9:00',
      'set an alarm for 5 today': '17:00',
      'set an alarm for tomorrow at 7 pm': 'own 12/13 19:00',
      'set an alarm for 7 am on friday': 'own 12/18 7:00',
      'wake me up at seven next tuesday': 'own 12/15 7:00',
      'set an alarm for sunday evening at eight': 'own 12/13 20:00',
      'set an alarm for 8 am the day after tomorrow': 'own 12/14 8:00',
      'set an alarm for 8 am on december 20th': 'own 12/20 8:00',
      'set an alarm for december twenty fourth at 6 pm': 'own 12/24 18:00',
      'set an alarm for the 20th at 8 am': 'own 12/20 8:00',
      'Set an alarm at 4 PM on the first of the month': 'own 1/1 16:00',
      'set an alarm for 8 am in 3 days': 'own 12/15 8:00',
      'set an alarm for 8 am a week from monday': 'own 12/21 8:00',
      'set an alarm for friday at 7 for the dentist': 'own 12/18 7:00 dentist',
    });
    expect((await c.answer('set an alarm for 7 am on friday'))!.spoken, 'Alarm set for 7 AM on Friday, December 18.', reason: 'how it rings was told with the first one');
  });

  test('after midnight "tomorrow" is asked about, and every answer names the day', () async {
    now = DateTime(2026, 12, 13, 2, 50);
    final names = HaleyNameMatch.instance;
    addTearDown(names.clear);
    Future<String> say(String w) async => (await c.answer(w))!.spoken;
    expect(await say('set an alarm for 6:30 tomorrow morning'), 'Did you mean This morning at 6:30 AM or Monday the 14th?');
    expect(await names.reply('this morning'), contains('6:30 AM today, Sunday'));
    await say('set an alarm for 6:30 tomorrow morning');
    expect(await names.reply('monday'), contains('Monday'));
    for (final w in ['remind me to call the bank at 3 pm tomorrow', 'wake me up tomorrow at 7', 'set an alarm for tomorrow night at 9']) {
      expect(await say(w), contains('or Monday the 14th?'), reason: w);
      names.clear();
    }
    // Said clearly, or the time has gone by today: nothing to ask.
    for (final w in ['set an alarm for 7 am on monday', 'set an alarm for 1 am tomorrow', 'set an alarm for 8 am the day after tomorrow']) {
      expect(await say(w), isNot(contains('Did you mean')), reason: w);
    }
    expect(await say('set an alarm for 11 tonight'), contains('11 PM today, Sunday'));
    now = DateTime(2026, 12, 13, 5, 1);
    expect(await say('set an alarm for 6:30 tomorrow morning'), isNot(contains('Did you mean')));
  });

  test('several at once, names, and the recogniser\'s slips', () async {
    await all({
      'set alarms for 7 and 7:30': '7:00 + 7:30',
      'set an alarm for 6 and 7 am': '6:00 + 7:00',
      'set two alarms for 6 and 6:15 am': '6:00 + 6:15',
      'set me one alarm for 7': '7:00',
      'set an alarm for 7 called gym': '7:00 gym',
      'set an alarm for 7 am to take my pills': '7:00 take my pills',
      'set a gym alarm for 6': '6:00 gym',
      'set an alarm for the gym at 6': '6:00 the gym',
      'set an alarm for noon, not midnight': '12:00',
      'set an alarm four 7 am': '7:00',
      'set an alarm 4 7:30': '7:30',
      'set alarm for for 30 pm': '16:30',
      'set an alarm at ate': '8:00',
      'sit an alarm for 7 am': '7:00',
    });
  });

  test('timers of any length', () async {
    for (final (said, secs, label) in <(String, int, String?)>[
      ('set a timer for 5 minutes', 300, null),
      ('set a timer 4 5 minutes', 300, null),
      ('set a timer for for minutes', 240, null),
      ('set a timer for to minutes', 120, null),
      ('set a timer for twenty five minutes', 1500, null),
      ('timer ninety seconds', 90, null),
      ('set a timer for a hundred and twenty seconds', 120, null),
      ('set a timer for an hour twenty', 4800, null),
      ('set a timer for 1 hour 30', 5400, null),
      ('set a timer for two and a half hours', 9000, null),
      ('set a timer for 2.5 hours', 9000, null),
      ('set a timer for a minute thirty', 90, null),
      ('set a timer for a quarter of an hour', 900, null),
      ('set a timer for three quarters of an hour', 2700, null),
      ('half hour timer', 1800, null),
      ('set a timer for 1 hour, 20 minutes and 5 seconds', 4805, null),
      ('a 45-minute timer', 2700, null),
      ('start a countdown of 10 minutes', 600, null),
      ('set a timer for 10', 600, null),
      ('set a timer for a few minutes', 180, null),
      ('set a timer until 3:30', 4800, null),
      ('set a timer for 5 pm', 10200, null),
      ('set a timer for the eggs for 6 minutes', 360, 'the eggs'),
      ('set a ten minute pasta timer', 600, 'pasta'),
      ('pasta timer 10 minutes', 600, 'pasta'),
      ('set a timer for 10 minutes to turn the chicken', 600, 'turn the chicken'),
      ('set a timer for 20 minutes called laundry', 1200, 'laundry'),
    ]) {
      sent.clear();
      SharedPreferences.setMockInitialValues({'haley_clock_timers_v1': true});
      await c.answer(said);
      expect(sent.singleOrNull?.action, 'android.intent.action.SET_TIMER', reason: said);
      expect(sent.single.extras['${_x}LENGTH'], secs, reason: said);
      expect(sent.single.extras['${_x}SKIP_UI'], true);
      expect(sent.single.extras['${_x}MESSAGE'], label ?? 'Haley timer', reason: said);
    }
  });

  test('an alarm and a timer, or two timers, in one sentence', () async {
    SharedPreferences.setMockInitialValues({'haley_clock_timers_v1': true});
    Future<List<Object?>> done(String said) async {
      sent.clear();
      await c.answer(said);
      return [for (final s in sent) s.extras['${_x}LENGTH'] ?? '${s.extras['${_x}HOUR']}:${s.extras['${_x}MINUTES']}'];
    }

    expect(await done('set an alarm for 6 a.m. and a timer for 10 minutes'), ['6:0', 600]);
    expect(await done('Set a five-minute timer and a twelve-minute timer'), [300, 720]);
    expect(await done('set a timer for 10 minutes and an alarm for half past five pm'), [600, '17:30']);
    expect((await c.answer('stop the timer named tea')), isNotNull);
  });

  test('talk about alarms, and other requests, set nothing', () async {
    for (final said in [
      'do I have an alarm at 7', 'is my alarm set for 7', "don't wake me up at 7", 'do not set an alarm for 7', 'tell mom to wake me up at 7',
      'will my alarm go off at 7', 'how do I set an alarm for 7', 'the fire alarm went off at 7', 'dad set the alarm for 7', 'what happens at 7',
      'when I set a timer for 10 minutes does it ring', 'she said the timer is for ten minutes', 'take a picture with a 5 second timer',
      'set the volume to 7', 'call mom at 7', 'cancel my 7 am alarm', 'play alarm by anne marie at 7',
      'what time is it', 'set a timer', 'set an alarm', 'open the door at 7',
    ]) {
      final got = await alarm(said);
      expect(got, isNot(matches(RegExp(r'^\d|SET_|^own'))), reason: '$said -> $got');
    }
  });

  test('reminders: daytime when am or pm is not said, repeating, and on a date', () async {
    await all({
      'remind me at 5 to call mom': '17:00 call mom',
      'remind me to call mom at 5 pm': '17:00 call mom',
      'remind me to take my pills at 9 every day': '9:00 1,2,3,4,5,6,7 take my pills',
      'remind me every monday at 8 am to take out the trash': '8:00 2 take out the trash',
      'remind me to buy 2 eggs at 6': '18:00 buy 2 eggs',
      'remind me to pay 1200 dollars at 4': '16:00 pay 1200 dollars',
      'remind me at eighteen hundred to lock up': '18:00 lock up',
      'remind me tomorrow at 9 to pay rent': '9:00 pay rent',
      'remind me tomorrow at 6 pm to water the plants': 'own 12/13 18:00 water the plants',
      'remind me on friday at 10 am to call the bank': 'own 12/18 10:00 call the bank',
      'remind me at 5 about friday dinner': '17:00 friday dinner',
      'remind me half an hour before 6 to leave': '17:30 leave',
    });
    sent.clear();
    await c.answer('remind me in half an hour to check on the 2 dogs');
    expect(sent.single.extras['${_x}LENGTH'], 1800);
    expect(sent.single.extras['${_x}MESSAGE'], 'check on the 2 dogs');
  });

  test('a repeat no clock has is said, and the alarm list opens', () async {
    for (final said in ['set an alarm for 7 on alternating Saturdays', 'set an alarm for 7 every other day', 'set an alarm at 9 the first of every month']) {
      sent.clear();
      expect((await c.answer(said))?.spoken, contains('No alarm was changed.'), reason: said);
      expect(sent.single.action, 'android.intent.action.SHOW_ALARMS', reason: said);
    }
  });

  test('turning off, snoozing and moving alarms', () async {
    Future<Map<String, Object?>> off(String said) async {
      sent.clear();
      await c.answer(said);
      expect(sent.single.action, 'android.intent.action.DISMISS_ALARM', reason: said);
      return {for (final e in sent.single.extras.entries) e.key.replaceFirst(_x, ''): e.value};
    }

    for (final said in ['cancel my alarm', 'turn off the alarm', 'stop the alarm', 'turn the alarm off', 'cancel my next alarm']) {
      expect(await off(said), {'SEARCH_MODE': 'android.next'}, reason: said);
    }
    expect(await off('cancel all my alarms'), {'SEARCH_MODE': 'android.all'});
    expect(await off('cancel my gym alarm'), {'SEARCH_MODE': 'android.label', 'MESSAGE': 'gym'});
    for (final said in ['cancel the 7 am alarm', 'turn off my alarm for seven in the morning', 'delete the oh seven hundred alarm', 'cancel the 7 alarm']) {
      expect(await off(said), {'SEARCH_MODE': 'android.time', 'HOUR': 7, 'MINUTES': 0, 'IS_PM': false}, reason: said);
    }
    // Without am or pm, the one about to ring is meant.
    next = (at: DateTime(2026, 12, 12, 16, 44), mine: false);
    expect(await off('cancel the 4:44 alarm'), {'SEARCH_MODE': 'android.time', 'HOUR': 4, 'MINUTES': 44, 'IS_PM': true});

    for (final (said, mins) in [('snooze', null), ('snooze the alarm', null), ('snooze for 5 minutes', 5), ('snooze it for ten more minutes', 10), ('snooze for half an hour', 30)]) {
      sent.clear();
      await c.answer(said);
      expect(sent.single.action, 'android.intent.action.SNOOZE_ALARM', reason: said);
      expect(sent.single.extras['${_x}SNOOZE_DURATION'], mins, reason: said);
    }

    next = (at: DateTime(2026, 12, 13, 7), mine: false);
    for (final said in ['move my 7 am alarm to 7:30', 'change my alarm to 7:30', 'move my alarm from 7 to half past seven']) {
      sent.clear();
      expect((await c.answer(said))!.spoken, contains('7:30 AM'), reason: said);
      expect([for (final s in sent) s.action.split('.').last], ['DISMISS_ALARM', 'SET_ALARM'], reason: said);
      expect(sent.first.extras['${_x}HOUR'], 7);
      expect(sent.first.extras['${_x}MINUTES'], 0);
    }
  });

  test("Haley's own dated alarm is cancelled like any other, and is not a timer", () async {
    await c.answer('set an alarm for 7 am on friday');
    expect((await c.answer('how much time is left'))!.spoken, isNot(contains('hours')));
    next = (at: DateTime(2026, 12, 18, 7), mine: true);
    expect((await c.answer("what's my alarm"))!.spoken, 'Your next alarm is at 7 AM on Friday, December 18.');
    expect((await c.answer('cancel my alarm'))!.spoken, 'Cancelled your 7 AM alarm.');
    expect(alerts.ringing, isEmpty);
  });

  test('a dated alarm: told once how it rings, and named beside the Clock ones', () async {
    expect((await c.answer('set an alarm for 7 am on friday'))!.spoken, contains('rings as my own notification'));
    expect((await c.answer('set an alarm for 8 am on december 20'))!.spoken, 'Alarm set for 8 AM on Sunday, December 20.');
    next = (at: DateTime(2026, 12, 13, 6, 30), mine: false);
    expect((await c.answer("what's my alarm"))!.spoken,
        'Your next alarm is at 6:30 AM tomorrow. I will also ring at 7 AM on Friday, December 18, and at 8 AM on Sunday, December 20.');
  });

  test('what is my alarm', () async {
    next = (at: DateTime(2026, 12, 13, 6, 30), mine: false);
    for (final said in ["what's my alarm", 'when is my next alarm', 'what time is my alarm set for', 'do I have an alarm set', 'is my alarm on',
      'what time do I wake up tomorrow', 'do I have an alarm for tomorrow', 'when does my alarm go off']) {
      expect((await c.answer(said))?.spoken, 'Your next alarm is at 6:30 AM tomorrow.', reason: said);
    }
    expect(sent, isEmpty);
    expect((await c.answer('show my alarms'))!.spoken, 'Your next alarm is at 6:30 AM tomorrow. I asked Clock to open your alarms.',
        reason: 'with no look at the screen here, she says only what she asked');
    expect(sent.single.action, 'android.intent.action.SHOW_ALARMS');
    next = (at: null, mine: false);
    expect((await c.answer("what's my alarm"))!.spoken, 'You have no alarm set.');
  });

  test('an alarm is called set only when Android shows it', () async {
    next = (at: DateTime(2026, 12, 13, 7), mine: false);
    expect((await c.answer('set an alarm for 7'))!.spoken, 'Alarm set for 7 AM tomorrow.');
    next = (at: DateTime(2026, 12, 12, 20), mine: false);
    expect((await c.answer('set an alarm for 7'))!.spoken, matches(RegExp(r'^I asked the Clock app to set an alarm for 7 AM (?:today|tomorrow)(?:, \w+)?\.$')));
  });

  test('a Clock timer: time left, pause, more time, cancel', () async {
    note = 'done';
    await c.answer('set a timer for 10 minutes');
    expect(alerts.ringing, isEmpty, reason: 'the Clock app counts it');
    now = now.add(const Duration(minutes: 4));
    expect((await c.answer('how much time is left'))!.spoken, '6 minutes left.');
    expect((await c.answer('pause the timer'))!.spoken, 'Paused the timer.');
    now = now.add(const Duration(minutes: 30));
    expect((await c.answer('how much time is left'))!.spoken, '6 minutes left, paused.');
    expect((await c.answer('resume the timer'))!.spoken, 'The timer is running again.');
    sent.clear();
    expect((await c.answer('add 5 minutes to the timer'))!.spoken, 'Added 5 minutes. 11 minutes left.');
    expect(sent.single.extras['${_x}LENGTH'], 660);
    expect((await c.answer('cancel the timer'))!.spoken, 'Cancelled the 11 minutes timer.');
    expect(pressed.where((p) => p != 'look' && !p.startsWith('find')), ['pause:Haley timer', 'resume:Haley timer', 'cancel:Haley timer', 'cancel:Haley timer']);
  });

  test('every timer can be stopped by voice: Clock only where Haley can reach it', () async {
    Future<int> inClock(String said) async {
      sent.clear();
      await c.answer(said);
      return sent.where((s) => s.action.endsWith('SET_TIMER')).length;
    }

    // No notification access: hers from the start.
    note = 'off';
    expect(await inClock('set a timer for 10 minutes'), 0);
    expect((await c.answer('cancel the timer'))!.spoken, 'Cancelled the 10 minutes timer.');
    // Clock shows no notice she can press: said once, then hers.
    note = 'none';
    sent.clear();
    expect((await c.answer('set a timer for 10 minutes'))!.spoken, contains('count the next ones myself'));
    expect(sent, hasLength(1));
    expect(await inClock('set a timer for 3 minutes called tea'), 0);
    expect((await c.answer('cancel the tea timer'))!.spoken, 'Cancelled the tea timer.');
  });

  test('a second timer beside one in Clock is hers, so each can be stopped by name', () async {
    note = 'done';
    await c.answer('set a timer for 10 minutes for the pasta');
    expect(alerts.ringing, isEmpty);
    await c.answer('set a timer for 3 minutes for the tea');
    expect(alerts.ringing.values.single.label, 'tea');
    expect((await c.answer('cancel the tea timer'))!.spoken, 'Cancelled the tea timer.');
    expect((await c.answer('cancel the pasta timer'))!.spoken, 'Cancelled the pasta timer.');
  });

  test('a Clock timer that stops obeying: never called cancelled, and the next one is hers', () async {
    note = 'done';
    await c.answer('set a timer for 10 minutes');
    note = 'failed';
    sent.clear();
    expect((await c.answer('cancel the timer'))!.spoken, contains('I asked Clock to open your timers.'));
    expect(sent.single.action, 'android.intent.action.SHOW_TIMERS');
    // Even when due, a generic intent cannot prove this specific clock timer stopped.
    now = now.add(const Duration(minutes: 11));
    sent.clear();
    expect((await c.answer('stop the timer'))!.spoken, contains('I asked Clock to open your timers.'));
    expect(sent.single.action, 'android.intent.action.SHOW_TIMERS');
    sent.clear();
    await c.answer('set a timer for 5 minutes');
    expect(sent, isEmpty);
    expect(alerts.ringing, hasLength(1));
  });

  test('a Clock timer Haley cannot find is never offered for undo, and she says so', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/undo');
    final calls = <String>[];
    HaleyUndo.instance = HaleyUndo();
    messenger.setMockMethodCallHandler(channel, (call) async { calls.add(call.method); return null; });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    // A phone already known to obey, whose Clock draws the timer's label where Haley cannot read it.
    SharedPreferences.setMockInitialValues({'haley_clock_timers_v1': true});
    note = 'none';
    final r = await c.answer('set a timer for 1 minute');
    await Future<void>.delayed(Duration.zero);
    expect(sent.last.action, 'android.intent.action.SET_TIMER');
    expect(r!.spoken, contains('cannot see that timer in Clock to undo it'));
    expect(calls, isNot(contains('did')));
    expect(pressed, contains('find:Haley timer'));
  });

  test('undo takes a Clock timer back', () async {
    // The phone keeps the list and calls the way back by its id.
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/undo');
    Object? id;
    HaleyUndo.instance = HaleyUndo();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'did') id = (call.arguments as Map)['id'];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    note = 'done';
    await c.answer('set a timer for 10 minutes');
    await Future<void>.delayed(Duration.zero);
    expect(alerts.ringing, isEmpty);
    Object? out;
    await messenger.handlePlatformMessage('haley/undo', const StandardMethodCodec().encodeMethodCall(MethodCall('reverse', id)),
        (data) => out = const StandardMethodCodec().decodeEnvelope(data!));
    expect((out! as Map)['say'], 'I cancelled that timer.');
    expect(pressed.last, 'cancel:Haley timer');
  });

  test('"pull up my clock" opens the Clock app, and nothing before it takes the words', () async {
    final card = firstSliceAnswerers(standard: c, withoutScreen: true);
    for (final said in ['pull up my clock', 'open the clock', 'open my clock app', 'bring up the clock', 'show me my clock', 'launch clock', 'open the clock app on my phone',
      'can you pull up my clock please', 'pull my clock up']) {
      expect(card.firstWhere((a) => a.wants(said)).answerer.name, 'standard_commands', reason: said);
      expect((await c.answer(said))!.spoken, 'Opening your clock.', reason: said);
    }
    expect(c.wants('open clock radio'), isFalse);
  });
}
