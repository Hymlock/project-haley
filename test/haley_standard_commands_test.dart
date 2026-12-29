import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_setting_routes.dart' show SettingSet;
import 'package:private_agent/services/haley_volume.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<IntentSpec> launched;
  late List<String> keys;
  late List<MethodCall> phoneCalls;
  var online = false;
  var screenOn = true;
  var phoneReply = 'OK';
  const phone = MethodChannel('test/phone_commands');

  bool Function(bool on) torchOn = (_) => true;
  HaleyStandardCommands make() => HaleyStandardCommands(
        launch: (s) async {
          launched.add(s);
          return true;
        },
        phone: phone,
        lastReply: () => 'The kettle is on.',
        online: () => online,
        screenKey: (k) async {
          keys.add(k);
          return screenOn;
        },
        torch: (on) async => torchOn(on),
        setBrightness: (_) async => true,
        clock: () => DateTime(2026, 12, 6),
        random: Random(1),
      );

  setUp(() {
    launched = [];
    keys = [];
    phoneCalls = [];
    online = false;
    screenOn = true;
    phoneReply = 'OK';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(phone, (c) async {
      phoneCalls.add(c);
      return phoneReply;
    });
  });

  Future<String?> say(String text) async => (await make().answer(text))?.spoken;

  test('phone Night Light uses its reviewed control or the Android display handoff', () async {
    final originalControl = HaleyStandardCommands.phoneNightLight;
    final originalRead = HaleyStandardCommands.readPhoneNightLight;
    addTearDown(() {
      HaleyStandardCommands.phoneNightLight = originalControl;
      HaleyStandardCommands.readPhoneNightLight = originalRead;
    });
    final requested = <bool>[];
    var result = SettingSet.done;
    HaleyStandardCommands.phoneNightLight = (on) async {
      requested.add(on);
      return result;
    };
    HaleyStandardCommands.readPhoneNightLight = () async => true;

    expect(await say('turn on night light'), 'Night Light is on.');
    expect(await say("turn my phone's night light off"), 'Night Light is off.');
    expect(await say('is night light on'), 'Night Light is on.');
    expect(await say('turn on the hall night light'), isNull);
    expect(HaleySkillBook.match('turn on night light')?.id, 'phone.night_light');
    expect(HaleySkillBook.match('turn on the hall night light')?.id, isNot('phone.night_light'));
    expect(requested, [true, false]);
    expect(launched, isEmpty);

    result = SettingSet.notSent;
    expect(await say('turn off night light'), contains('Display settings'));
    expect(launched.single.action, 'android.settings.DISPLAY_SETTINGS');
    expect(requested, [true, false, false]);

    result = SettingSet.unknown;
    expect(await say('turn on night light'), contains('could not confirm'));
    expect(launched, hasLength(1), reason: 'do not retry or report an uncertain change as done');

    expect(await say('open night light settings'), contains('Display settings'));
    expect(launched, hasLength(2));
    expect(requested, [true, false, false, true], reason: 'opening a page never writes');
  });

  test('a quiet mode with an end goes to the phone with its end, and says what was really set', () async {
    phoneReply = 'OK_UNTIL';
    final now = DateTime(2026, 12, 6);
    for (final (said, mode) in [('do not disturb for two hours', 'dnd_on'), ('silence my phone for 2 hours', 'silent'), ('put my phone on vibrate for 2 hours', 'vibrate')]) {
      phoneCalls.clear();
      expect(await say(said), contains(' until '), reason: said);
      expect(phoneCalls.single.arguments, {'mode': mode, 'until': now.add(const Duration(hours: 2)).millisecondsSinceEpoch}, reason: said);
    }
    phoneCalls.clear();
    expect(await say('turn on do not disturb until 7 am'), contains('until 7 AM'));
    final end = DateTime.fromMillisecondsSinceEpoch((phoneCalls.single.arguments as Map)['until'] as int);
    expect((end.hour, end.minute, end.isAfter(now)), (7, 0, true));
    phoneReply = 'OK';
    expect(await say('do not disturb until 7 am'), contains('I could not set its end'));
    phoneCalls.clear();
    expect(await say('do not disturb until the cows come home'), contains('changed nothing'));
    expect(phoneCalls, isEmpty);
    expect(HaleyStandardCommands.soundOnly('do not disturb until 7 am'), true);
  });

  test('"from now" is a length of time, for timers, alarms and reminders (phone, Dec 12)', () async {
    for (final (said, secs) in [
      ('Set a timer for 1 minute from now', 60),
      ('set a timer for one minute from', 60),
      ('A timer for one minute from now', 60),
      ('set a timer for twenty five minutes from right now', 1500),
      ('set a timer in 10 minutes', 600),
      ('set a timer for ten minutes from now called eggs', 600),
      ('remind me one minute from now to check the oven', 60),
      ('remind me to call mom 20 minutes from now', 1200),
      ('set a timer for five minutes', 300),
    ]) {
      launched.clear();
      await say(said);
      expect(launched.singleOrNull?.extras['android.intent.extra.alarm.LENGTH'], secs, reason: said);
    }
    for (final said in ['An alarm for ten minutes from now', 'set an alarm ten minutes from now', 'wake me up ten minutes from now', 'set an alarm for ten minutes from']) {
      launched.clear();
      await say(said);
      expect(launched.singleOrNull?.extras['android.intent.extra.alarm.MINUTES'], 10, reason: said);
    }
  });

  test('a timer or alarm is taken by what was meant, not by one small word (phone, Dec 12)', () async {
    for (final (said, secs, label) in [
      ('Set it one minute timer, please', 60, 'Haley timer'),
      ('set a one-minute timer', 60, 'Haley timer'),
      ('I need a ten minute timer', 600, 'Haley timer'),
      ('can you start me a timer for twenty five minutes', 1500, 'Haley timer'),
      ('set the timer 4 10 minutes', 600, 'Haley timer'),
      ('set a timer for half an hour', 1800, 'Haley timer'),
      ('a half an hour timer', 1800, 'Haley timer'),
      ('set a timer for one hour and twenty minutes', 4800, 'Haley timer'),
      ('set a timer for an hour and a half', 5400, 'Haley timer'),
      ('set a timer for a couple of minutes', 120, 'Haley timer'),
      ('set it 90 second timer for the eggs', 90, 'the eggs'),
    ]) {
      launched.clear();
      await say(said);
      expect(launched.singleOrNull?.action, 'android.intent.action.SET_TIMER', reason: said);
      expect(launched.single.extras['android.intent.extra.alarm.LENGTH'], secs, reason: said);
      expect(launched.single.extras['android.intent.extra.alarm.MESSAGE'], label, reason: said);
    }
    for (final said in [
      'cancel the ten minute timer', 'add five minutes to the timer', 'how do timers for ten minutes work',
      'is the ten minute timer done', 'stop the one minute timer', 'tell mom the timer is ten minutes', 'dont set a ten minute timer',
      'what is my ten minute timer at',
    ]) {
      expect(HaleyStandardCommands.timerMeant(said), isNull, reason: said);
    }
    for (final said in ['set it an alarm for 7 am', 'I need an alarm at 7 am', 'I need a 7 am alarm', 'sit an alarm for 7 am', 'set an alarm for 7 am']) {
      launched.clear();
      await say(said);
      expect(launched.singleOrNull?.extras['android.intent.extra.alarm.HOUR'], 7, reason: said);
    }
  });

  test('"Do you have the ability to..." is answered from the skill book', () async {
    final c = make();
    for (final said in ['Do you have the ability to make pictures for me', 'are you able to set alarms?', 'do you know how to translate']) {
      final out = await c.answer(said);
      expect(out?.spoken ?? '', startsWith('Yes, I can do that'), reason: said);
    }
    expect(c.wants('can you make me a picture of a goat'), isFalse);
    expect(c.wants('do you know how to get to heaven'), isFalse);
  });

  test('settings requests open Android without changing volume or brightness', () async {
    final requested = <IntentSpec>[];
    var mutate = 0;
    var available = true;
    final commands = HaleyStandardCommands(
      launch: (intent) async {
        requested.add(intent);
        return available;
      },
      setBrightness: (_) async { mutate++; return false; },
    );
    expect((await commands.answer('show my brightness settings'))?.spoken,
        'Here are the display settings.');
    expect((await commands.answer('open media volume settings'))?.spoken,
        'Here are the sound settings.');
    expect(requested.map((r) => r.action),
        ['android.settings.DISPLAY_SETTINGS', 'android.settings.SOUND_SETTINGS']);
    expect(mutate, 0);
    available = false;
    expect((await commands.answer('open display settings'))?.spoken,
        'Android could not open that.');
    expect((await commands.answer('set brightness to 50 percent'))?.spoken,
        'I could not change the brightness. For that, allow Modify system settings in Permissions.');
    expect(mutate, 1);
    expect(requested.length, 3);
  });

  test('timers go to the Clock app without opening it', () async {
    expect(await say('Hey Haley, set a timer for 10 minutes'), 'I asked Clock to set a timer for 10 minutes.');
    expect(launched.single.action, 'android.intent.action.SET_TIMER');
    expect(launched.single.extras['android.intent.extra.alarm.LENGTH'], 600);
    expect(launched.single.extras['android.intent.extra.alarm.SKIP_UI'], true);
    expect(await say('set a timer for one hour and thirty minutes'), 'I asked Clock to set a timer for 1 hour and 30 minutes.');
    expect(await say('five minute timer'), 'I asked Clock to set a timer for 5 minutes.');
    expect(await say('Timer, three and a half minutes'), 'I asked Clock to set a timer for 3 minutes and 30 seconds.');
    expect(await say('cancel the timer'), contains('stop a ringing timer'));
    expect(launched.last.action, 'android.intent.action.DISMISS_TIMER');
    expect(await say('what alarms do I have'), contains('alarms'));
    expect(launched.last.action, 'android.intent.action.SHOW_ALARMS');
  });

  test('an alarm is turned off by its time, with the half of the day named', () async {
    for (final phrase in [
      'cancel the 4:44 alarm',
      'turn off my 4:44 PM alarm',
      'dismiss the alarm at 4:44',
      'stop the four forty four alarm',
    ]) {
      final pm = phrase.contains('PM');
      expect(await say(phrase), contains('turn off your 4:44 ${pm ? 'PM' : 'AM'} alarm'));
      expect(launched.last.action, 'android.intent.action.DISMISS_ALARM');
      expect(launched.last.extras['android.intent.extra.alarm.IS_PM'], pm);
      expect(launched.last.extras['android.intent.extra.alarm.HOUR'], 4);
    }
    expect(await say('cancel my alarm'), contains('next alarm'));
    expect(launched.last.action, 'android.intent.action.DISMISS_ALARM');
  });

  test('alarm creation distinguishes handoff, Android chooser, and failure', () async {
    var state = 'handedOff';
    final c = HaleyStandardCommands(clockLaunch: (s) async {
      launched.add(s);
      return state;
    });
    Future<String?> ask() async => (await c.answer('set an alarm for 4:44 AM'))?.spoken;
    expect(await ask(), matches(RegExp(r'^I asked the Clock app to set an alarm for 4:44 AM (?:today|tomorrow)(?:, \w+)?\.$')));
    expect(launched.single.action, 'android.intent.action.SET_ALARM');
    expect(launched.single.extras['android.intent.extra.alarm.HOUR'], 4);
    expect(launched.single.extras['android.intent.extra.alarm.MINUTES'], 44);
    state = 'chooseClock';
    expect(await ask(), 'Choose a Clock app to finish setting the alarm.');
    state = 'unavailable';
    expect(await ask(), 'The Clock app did not take the alarm.');
  });

  test('noon and weekday alarm requests match without changing the wrong alarm', () async {
    final c = HaleyStandardCommands(
      clockLaunch: (intent) async { launched.add(intent); return 'handedOff'; },
      launch: (intent) async { launched.add(intent); return true; },
    );
    expect((await c.answer('alarm for noon'))?.spoken, contains('12 PM'));
    expect(launched.last.extras['android.intent.extra.alarm.HOUR'], 12);
    expect((await c.answer('alarms on weekdays'))?.spoken, contains('cannot filter'));
    expect(launched.last.action, 'android.intent.action.SHOW_ALARMS');
    expect(launched.last.extras, isEmpty);
  });

  test('estimate from local handoff and never pretend to extend a countdown', () async {
    var now = DateTime(2050, 1, 1);
    final c = HaleyStandardCommands(
      clock: () => now,
      launch: (intent) async { launched.add(intent); return true; },
    );
    expect(c.wants('add five minutes'), isFalse);
    expect((await c.answer('how long is left'))?.spoken, contains('cannot see the countdown'));
    expect(launched.last.action, 'android.intent.action.SHOW_TIMERS');
    expect((await c.answer('ten minute timer'))?.spoken, contains('asked Clock'));
    now = now.add(const Duration(minutes: 2));
    expect((await c.answer('how long is left on my timer'))?.spoken, contains('8 minutes left'));
    final before = launched.length;
    expect((await c.answer('add five minutes'))?.spoken, contains('cannot add time'));
    expect(launched, hasLength(before));
    expect((await c.answer('add five minutes to the pasta timer'))?.spoken, contains('did not add time'));
    expect(launched.last.action, 'android.intent.action.SHOW_TIMERS');
    now = now.add(const Duration(minutes: 12));
    expect(c.wants('add five minutes'), isFalse);
  });

  test('quick answers work offline', () async {
    expect(await say('what is 15 percent of 80'), '12.');
    // In words, as speech often writes them (owner's phone, Dec 12).
    for (final (said, want) in [
      ('what is seven times eight', '56.'), ("what's twelve plus nine", '21.'), ('what is ten minus four', '6.'),
      ('what is ten minus minus four', '14.'), ('what is negative three times 4', '-12.'),
      ('what is twenty five times four', '100.'), ('what is a hundred and twenty divided by six', '20.'),
      ('what is two thousand five hundred plus one', '2501.'), ('what is three point one four times two', '6.28.'),
      ('what is fifteen percent of two hundred', '30.'), ('what is seven times eight equal', '56.'),
    ]) {
      expect(await say(said), want, reason: said);
    }
    expect(HaleyStandardCommands.figures('someone told a stone to lighten up'), 'someone told a stone to lighten up');
    expect(await say('what is 7 times 6'), '42.');
    expect(await say('what is 1 divided by 0'), 'You cannot divide by zero.');
    expect(await say('convert 5 miles to kilometers'), '5 miles is 8.047 kilometers.');
    expect(await say('what is 100 fahrenheit in celsius'), contains('37.8 degrees Celsius'));
    expect(await say('how many days until christmas'), '19 days, on December 25.');
    expect(await say('how do you spell cat'), 'C, A, T');
    expect(await say('flip a coin'), anyOf('Heads.', 'Tails.'));
    expect(await say('repeat that'), 'The kettle is on.');
    expect(await say('what can you do'), contains('Areas I cover'));
  });

  test('how long until a time is counted from the clock, and only a time', () {
    final now = DateTime(2026, 12, 12, 14, 10, 20);
    for (final (said, want) in [
      ('how long until 5 pm', '2 hours and 50 minutes until 5 PM.'), ('how long until five', '2 hours and 50 minutes until 5 PM.'),
      ('how many minutes till half past two', '20 minutes until 2:30 PM.'), ('how much time do i have before 17:30', '3 hours and 20 minutes until 5:30 PM.'),
      ('how long until noon', '21 hours and 50 minutes until 12 PM tomorrow.'), ('how long is it until 7 am tomorrow', '16 hours and 50 minutes until 7 AM tomorrow.'),
      ('how long until 2:11', '40 seconds until 2:11 PM.'),
      ('how long until christmas', null), ('how long until my meeting at 5', null), ('how long until 5 people arrive', null),
      ('how long to boil an egg', null), ('how many hours to paris', null), ('how long until the 5 pm train leaves', null),
    ]) {
      expect(HaleyStandardCommands.timeUntil(said, now), want, reason: said);
    }
  });

  test('sound modes and calls use the phone channel and report missing access', () async {
    expect(await say('put the phone on vibrate'), 'The phone is on vibrate.');
    expect(phoneCalls.single.arguments, {'mode': 'vibrate'});
    phoneReply = 'NEEDS_ACCESS';
    expect(await say('turn on do not disturb'), contains('Do Not Disturb access'));
    expect(launched.last.action, 'android.settings.NOTIFICATION_POLICY_ACCESS_SETTINGS');
    phoneReply = 'NO_CALL';
    expect(await say('hang up'), 'There is no call to end.');
  });

  test('answer and hang up distinguish a locked phone from missing or revoked permission', () async {
    for (final command in {'answer the call': 'answer', 'hang up': 'end'}.entries) {
      for (final rejected in {
        'LOCKED': 'Unlock your phone',
        'NEEDS_PERMISSION': 'Android is asking',
        'REVOKED': 'Check Answer calls',
      }.entries) {
        phoneReply = rejected.key;
        expect(await say(command.key), contains(rejected.value));
        expect(phoneCalls.last.method, 'call');
        expect(phoneCalls.last.arguments, {'action': command.value});
      }
    }
    expect(launched, isEmpty);
  });

  test('screen keys need screen control', () async {
    expect(await say('lock the phone'), 'Locking the screen.');
    expect(keys, ['lock']);
    screenOn = false;
    expect(await say('show recent apps'), contains('Screen Control'));
  });

  test('switches Android reserves open its panel; navigation needs Online', () async {
    expect(await say('turn off wifi'), contains('only you'));
    expect(launched.last.action, 'android.settings.panel.action.WIFI');
    expect(await say('navigate to the airport'), contains('Want me to turn them on'));
    online = true;
    expect(await say('navigate to the airport'), 'Starting directions to the airport.');
    expect(launched.last.data, 'google.navigation:q=the%20airport');
  });

  test('flashlight and home: the real result is said (one code for the card and her screen)', () async {
    final c = make(), asked = <bool>[];
    torchOn = (on) { asked.add(on); return on; };
    expect((await c.answer('turned on the flash light'))!.spoken, 'Flashlight on.');
    expect((await c.answer('torch off'))!.spoken, contains('could not reach'));
    expect(asked, [true, false]);
    expect((await c.answer('go home'))!.spoken, 'Here is your home screen.');
    expect(launched.last.category, 'android.intent.category.HOME');
    expect(c.wants('home'), isFalse, reason: 'the word alone is not an order');
    expect(c.wants('navigate home'), isTrue);
    torchOn = (_) => true;
  });

  test('leaves everything else to Jarvis', () {
    final c = make();
    for (final t in ['open settings', 'tell me about black holes', 'navigate to the settings page', 'turn on dark mode in settings']) {
      expect(c.wants(t), isFalse, reason: t);
    }
  });

  test('every standard command has a skill book entry', () {
    for (final (phrase, id) in [
      ('set a timer for ten minutes', 'plan.alarm'), ('cancel the timer', 'plan.timer'), ('repeat that', 'talk.repeat'),
      ('what can you do', 'talk.help'), ('what is 15 percent of 80', 'plan.math'), ('put the phone on vibrate', 'phone.dnd'),
      ('hang up', 'phone.call_answer'), ('lock the screen', 'phone.lock'), ('navigate to the airport', 'phone.maps'),
      ('take a selfie', 'phone.camera_shot'), ('switch to dark mode', 'app.theme'), ('turn off bluetooth', 'phone.settings'),
    ]) {
      expect(HaleySkillBook.match(phrase)?.id, id, reason: phrase);
    }
  });

  test('with the shell route on, phone switches flip and are read back; off, the panel opens', () async {
    final ran = <String>[];
    var state = <String, String>{'wifi_on': '1', 'bluetooth_on': '0', 'airplane_mode_on': '0'};
    var ready = true, dropped = false, stuck = false;
    final c = HaleyStandardCommands(
      launch: (s) async => true,
      phone: const MethodChannel('test/phone_commands'),
      shell: (cmd) async {
        ran.add(cmd);
        if (!ready) return null;
        if (cmd == 'echo HALEY_READY') return 'HALEY_READY';
        if (dropped) return null;
        String set(String key, bool on) {
          if (!stuck) state[key] = on ? '1' : '0';
          return state[key]!;
        }
        if (cmd.contains('set-wifi-enabled')) return set('wifi_on', cmd.contains('enabled ||'));
        if (cmd.contains('bluetooth_manager')) return set('bluetooth_on', cmd.contains('enable ||'));
        if (cmd.contains('airplane-mode')) return set('airplane_mode_on', cmd.contains('enable;') || cmd.contains('enable >'));
        return null;
      },
    );
    expect((await c.answer('turn off wifi'))!.spoken, 'Wi-Fi is off.');
    expect(state['wifi_on'], '0');
    expect((await c.answer('turn on bluetooth'))!.spoken, 'Bluetooth is on.');
    stuck = true;
    expect((await c.answer('turn on wifi'))!.spoken, 'Android did not switch it, so it is still off. Android only lets you flip this one, so here is its switch.');
    stuck = false;
    dropped = true;
    expect((await c.answer('turn off wifi'))!.spoken, contains('not sure it changed'));
    dropped = false;
    ready = false;
    expect((await c.answer('turn on wifi'))!.spoken, contains("Android's Wi-Fi switch"));
    expect(HaleyStandardCommands.switchFor('turn on the flashlight'), isNull);
    expect(HaleyStandardCommands.switchFor('turn on dark mode'), isNull, reason: "Haley's own theme");
    var level = 3;
    expect(await HaleyVolume.shellVolume((cmd) async {
      final m = RegExp(r'--set (\d+)').firstMatch(cmd);
      if (m != null) level = int.parse(m[1]!);
      return 'volume is $level in range [0..15]';
    }, 0.5), isTrue);
    expect(level, 8);
    Future<String?> Function(String) bright(String read) => (cmd) async => cmd == 'echo HALEY_READY' ? 'HALEY_READY' : read;
    expect(await HaleyStandardCommands.shellBrightness(bright('128 0'), 0.5), isTrue);
    expect(HaleyStandardCommands.shellBrightness(bright('128 1'), 0.5), throwsStateError, reason: 'written but adaptive still on: not confirmed');
    expect(await HaleyStandardCommands.shellBrightness((cmd) async => null, 0.5), isFalse, reason: 'no shell: nothing written');
    // Only documented values are readings.
    state['wifi_on'] = 'null';
    stuck = true;
    ready = true;
    expect((await c.answer('turn on wifi'))!.spoken, contains('not clear'));
  });

  test('reminders ring through the Clock app: a labelled timer or a one-time alarm, never claimed without one', () async {
    final launched = <IntentSpec>[];
    final c = HaleyStandardCommands(
      clock: () => DateTime(2026, 12, 9, 14, 0),
      launch: (s) async {
        launched.add(s);
        return true;
      },
      clockLaunch: (s) async {
        launched.add(s);
        return 'handedOff';
      },
    );
    Future<String?> ask(String t) async => (await c.answer(t))?.spoken;
    expect(await ask('remind me to call mom at 5 pm'), contains('5 PM today, called "call mom"'));
    expect(launched.last.extras['android.intent.extra.alarm.MESSAGE'], 'call mom');
    expect(launched.last.extras['android.intent.extra.alarm.HOUR'], 17);
    expect(await ask('remind me in 20 minutes to check the oven'), contains('timer for 20 minutes called "check the oven"'));
    expect(launched.last.extras['android.intent.extra.alarm.LENGTH'], 1200);
    expect(await ask('Remind me to take my pills in an hour.'), contains('timer for 1 hour called "take my pills"'));
    expect(await ask('set a reminder for 9 am tomorrow to pay rent'), contains('9 AM tomorrow, called "pay rent"'));
    expect(await ask('set a reminder for tomorrow at 9 am to pay rent'), contains('9 AM tomorrow, called "pay rent"'));
    final before = launched.length;
    expect(await ask('remind me tomorrow at 6 pm to water the plants'), contains('did not set'));
    expect(await ask('remind me to buy milk'), contains('Nothing was set'));
    expect(launched.length, before);
  });

  test('brighter and dimmer said loosely set a fixed level', () {
    final c = HaleyStandardCommands();
    for (final t in ['make the screen brighter', 'turn up the brightness', 'make my screen dimmer', 'turn down the brightness']) {
      expect(c.wants(t), isTrue, reason: t);
    }
  });

  test('the gallery opens by name when Android has a default, and only then counts as opened (owner, Dec 9)', () async {
    final launched = <IntentSpec>[];
    final withDefault = HaleyStandardCommands(
      launch: (s) async {
        launched.add(s);
        return true;
      },
      defaultApp: (_) async => 'com.example.gallery',
    );
    final r = await withDefault.answer('open the gallery');
    expect(launched.single.package, 'com.example.gallery');
    expect(r!.result, {'outcome': 'done'});
    final chooser = HaleyStandardCommands(launch: (_) async => true, defaultApp: (_) async => null);
    expect((await chooser.answer('open the gallery'))!.result, {'outcome': 'unknown'});
    expect((await chooser.answer('open youtube.com'))?.result, isNull);
  });

  test('brightness by a word, and a search in an app is not the name of an app', () {
    final c = HaleyStandardCommands(shell: (_) async => null);
    for (final w in ['turn the brightness to half', 'brightness to max', 'turn the brightness all the way down', 'set my screen brightness to low', 'open youtube and search for cooking pasta']) {
      expect(c.wants(w), true, reason: w);
    }
  });

  test('ounces in a cup, Bluetooth said the other way round, and quiet with an end to it', () async {
    final opened = <IntentSpec>[];
    final c = HaleyStandardCommands(shell: (_) async => null, launch: (i) async { opened.add(i); return true; });
    expect((await c.answer('how many ounces in a cup'))?.spoken, '1 cup is 8 fluid ounces.');
    expect((await c.answer('how many ounces in a pound'))?.spoken, '1 pound is 16 ounces.');
    expect((await c.answer('turn bluetooth off'))?.spoken, contains("Android's Bluetooth page"));
    expect(opened.single.action, 'android.settings.BLUETOOTH_SETTINGS');
    expect(c.wants('turn on do not disturb until 7 am'), true);
    expect(c.wants('turn on the oven until 7 am'), false);
  });

  test('an event by its own name, and one with no day is asked about', () async {
    final now = DateTime(2026, 12, 13, 12); // a Sunday
    for (final (said, title, start) in [
      ('add dentist appointment on friday at 2 pm', 'Dentist appointment', DateTime(2026, 12, 18, 14)),
      ('schedule lunch with sam tomorrow at noon', 'Lunch with sam', DateTime(2026, 12, 14, 12)),
      ('add a doctor appointment tomorrow at 9 am', 'Doctor appointment', DateTime(2026, 12, 14, 9)),
      ('create a meeting on friday at 3', 'Meeting', DateTime(2026, 12, 18, 15)),
    ]) {
      final e = HaleyStandardCommands.calendarEvent(said, now);
      expect((e?.title, e?.start), (title, start), reason: said);
    }
    for (final said in ['add milk to my shopping list', 'create a class diagram', 'make a party playlist', 'add a reminder', 'schedule a backup tomorrow at 2 am', 'call with sam']) {
      expect(HaleyStandardCommands.calendarEvent(said, now), isNull, reason: said);
    }
    final opened = <IntentSpec>[];
    final c = HaleyStandardCommands(launch: (i) async { opened.add(i); return true; }, clock: () => now);
    expect((await c.answer('add dentist appointment'))?.spoken, startsWith('When is it?'));
    expect(opened, isEmpty);
  });

  test('several timers in one request, and the size of the text', () {
    expect(HaleyStandardCommands.timersMeant('set two timers for 5 and 10 minutes'), [300, 600]);
    expect(HaleyStandardCommands.timersMeant('set timers for five, ten and fifteen minutes'), [300, 600, 900]);
    for (final t in ['set a timer for 10 minutes', 'set a timer for 1 hour and 10 minutes', 'set a timer for 2 and a half minutes']) {
      expect(HaleyStandardCommands.timersMeant(t), isNull, reason: t);
    }
    final c = HaleyStandardCommands(shell: (_) async => null);
    expect(c.wants('make the text bigger'), true);
    expect(c.wants('make the text bigger in the second paragraph'), false);
  });

  test('roots and powers, days to the birthday, and a web address after "open Chrome and"', () async {
    final opened = <IntentSpec>[];
    final c = HaleyStandardCommands(launch: (i) async { opened.add(i); return true; }, clock: () => DateTime(2026, 12, 13, 12), shell: (_) async => null);
    expect((await c.answer('what is the square root of 144'))?.spoken, '12.');
    expect((await c.answer('what is 12 squared'))?.spoken, '144.');
    expect((await c.answer('2 to the power of 10'))?.spoken, '1024.');
    final was = HaleyStandardCommands.birthday;
    addTearDown(() => HaleyStandardCommands.birthday = was);
    HaleyStandardCommands.birthday = () async => null;
    expect((await c.answer('how many days until my birthday'))?.spoken, contains('have not told me'));
    HaleyStandardCommands.birthday = () async => 'March 3rd';
    expect((await c.answer('how many days until my birthday'))?.spoken, startsWith('80 days'));
    expect((await c.answer('how many days until July 4th'))?.spoken, startsWith('203 days'));
    expect((await c.answer('open chrome and go to wikipedia.org'))?.spoken, contains('wikipedia.org'));
    expect(opened.single.data, 'https://wikipedia.org');
  });

  test('weeks to a date, minutes in a day, a tip, two dice and a number between', () async {
    final c = HaleyStandardCommands(clock: () => DateTime(2026, 12, 13, 12), shell: (_) async => null);
    expect((await c.answer('how many weeks until Christmas'))?.spoken, '1 week and 5 days.');
    expect((await c.answer('how many minutes in a day'))?.spoken, contains('1440 minutes'));
    expect((await c.answer('how many days are in a week'))?.spoken, contains('7 days'));
    expect((await c.answer('what is 15 percent tip on 60 dollars'))?.spoken, 'The tip is \$9, so \$69 in all.');
    expect((await c.answer('roll two dice'))?.spoken, matches(r'^You rolled [1-6] and [1-6], \d+ in all\.$'));
    final n = int.parse((await c.answer('pick a number between 1 and 50'))!.spoken.replaceAll('.', ''));
    expect(n, inInclusiveRange(1, 50));
  });

  test('an alarm is changed in the clock and not in her memory; notifications muted for a time; closing all apps', () {
    for (final t in ['change my 6 30 alarm to 7', 'change my 6:30 alarm to 7 am', 'change my brightness to half', 'change my dentist appointment to Monday']) {
      expect(OwnerMemory.commandOf(t), MemoryCommand.none, reason: t);
    }
    expect(OwnerMemory.commandOf('change my locker code to blue'), MemoryCommand.write);
    final c = HaleyStandardCommands(shell: (_) async => null);
    expect(c.wants('change my 6 30 alarm to 7'), true);
    expect(c.wants('close all my apps'), true);
    expect(HaleyStandardCommands.quietAsk('mute my notifications for an hour'), (mode: 'dnd_on', end: 'for an hour'));
  });
}
