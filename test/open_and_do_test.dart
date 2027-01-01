import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/app_launcher_service.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_landing.dart';
import 'package:private_agent/services/haley_multi_request.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_screen_goal.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "Open X and do Y" from the words, through the real routing of the card and of her screen
/// (RedMagic, Dec 30: two Clock apps, no default; "open the clock app and show me the timer").
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final did = <String>[];
  late List<Map<String, String>> apps;
  final defaultBefore = AppLauncherService.phoneDefault;

  // ZTE's clock as the RedMagic showed it (Dec 30): a tab bar whose tabs hold their name, and the
  // selected state on the name, not on the tab. It opens on Alarm, whatever it was asked.
  var tab = 'Alarm';
  List<ScreenNode> clockScreen() => [
        for (final (i, name) in ['Alarm', 'World clock', 'Stopwatch', 'Timer'].indexed) ...[
          ScreenNode(index: i * 2, text: '', contentDescription: '', className: 'android.widget.LinearLayout', viewId: 'tab$i',
              isClickable: true, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true,
              left: 26 + i * 291, top: 2428, right: 317 + i * 291, bottom: 2623, centerX: 171 + i * 291, centerY: 2525),
          ScreenNode(index: i * 2 + 1, text: name, contentDescription: '', className: 'android.widget.TextView', viewId: '',
              isClickable: false, isEditable: false, isScrollable: false, isCheckable: false, isEnabled: true, isSelected: tab == name,
              left: 123 + i * 291, top: 2541, right: 219 + i * 291, bottom: 2590, centerX: 171 + i * 291, centerY: 2565),
        ],
      ];
  String tabAt(int x) => clockScreen().firstWhere((n) => n.text.isNotEmpty && (n.centerX - x).abs() < 140).text;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    did.clear();
    tab = 'Alarm';
    HaleyLanding.step = Duration.zero;
    HaleyLanding.readForTest = () async => clockScreen();
    HaleyLanding.tapForTest = (x, y) async {
      did.add('tap ${tabAt(x)}');
      tab = tabAt(x);
      return true;
    };
    apps = [
      {'label': 'Clock', 'package': 'com.google.android.deskclock'},
      {'label': 'Clock', 'package': 'zte.com.cn.alarmclock'},
      {'label': 'WhatsApp', 'package': 'com.whatsapp'},
      {'label': 'Notes', 'package': 'com.alpha.notes'},
      {'label': 'Notes', 'package': 'com.beta.notes'},
    ];
    HaleyHeadlessTurn.cardUnlocked = true;
    HaleyStandardCommands.intentLaunchForTest = (s) async {
      did.add('launch ${s.action.split('.').last} ${s.package ?? ''}'.trim());
      return true;
    };
    AppLauncherService.phoneDefault = (_) async => null;
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (_) async => 1);
    // The clock every alarm goes to: with no default, the maker's own (HaleyClockCommands).
    messenger.setMockMethodCallHandler(const MethodChannel('haley/clock_commands'), (c) async =>
        c.method == 'clockPackage' ? 'zte.com.cn.alarmclock' : 'handedOff');
    messenger.setMockMethodCallHandler(const MethodChannel('haley/voice_apps'), (c) async {
      if (c.method == 'apps') return apps;
      if (c.method == 'open') {
        did.add('open ${c.arguments}');
        final label = apps.firstWhere((a) => a['package'] == c.arguments, orElse: () => {'label': '${c.arguments}'})['label'];
        return 'I asked Android to open $label.';
      }
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('installed_apps'), (c) async {
      if (c.method == 'getInstalledApps') {
        return [for (final a in apps) {'name': a['label'], 'package_name': a['package']}];
      }
      if (c.method == 'startApp') did.add('start ${(c.arguments as Map)['package_name']}');
      return true;
    });
  });

  tearDown(() {
    HaleyLanding.readForTest = null;
    HaleyLanding.tapForTest = null;
    HaleyHeadlessTurn.cardUnlocked = false;
    HaleyStandardCommands.intentLaunchForTest = null;
    HaleyScreenGoal.canForTest = null;
    HaleyScreenGoal.runForTest = null;
    AppLauncherService.phoneDefault = defaultBefore;
    HaleyNameMatch.instance.clear();
    for (final c in ['flutter_tts', 'haley/clock_commands', 'haley/voice_apps', 'installed_apps']) {
      messenger.setMockMethodCallHandler(MethodChannel(c), null);
    }
  });

  group('card', () {
    test('"open the clock app and show me the timer" opens the clock, then its timers, with no question', () async {
      final out = await HaleyHeadlessTurn().dispatchFromHome('open the clock app and show me the timer');
      expect(out['handled'], true);
      expect(out['spoken'], 'Opening your clock. Here are your timers in the Clock app.');
      expect(out['working'], isNot(true)); // not the queue card
      expect(did, ['launch MAIN zte.com.cn.alarmclock', 'launch SHOW_TIMERS', 'tap Timer']);
      expect(tab, 'Timer');
    });

    test('as the card really sends it (marked as steps), it is done in order, never the queue card', () async {
      final out = await HaleyHeadlessTurn().dispatchFromHome('${HaleyHeadlessTurn.stepsMark}open the clock app and show me the timer');
      expect(out['spoken'], 'Opening your clock. Here are your timers in the Clock app.');
      expect(out['working'], isNot(true));
      expect(did, ['launch MAIN zte.com.cn.alarmclock', 'launch SHOW_TIMERS', 'tap Timer']);
    });

    test('where Clock will not change tab, what she did is still said, with the tab to tap', () async {
      HaleyLanding.tapForTest = (x, y) async { did.add('tap'); return true; }; // the tap does not take
      tab = 'Timer';
      final out = await HaleyHeadlessTurn().dispatchFromHome('show my alarms');
      expect('${out['spoken']}', isNot(contains('Here are your alarms')), reason: 'never said before she has seen it');
      expect('${out['spoken']}', endsWith('I opened Clock, but it did not show its Alarm tab; tap Alarm there.'));
      tab = 'Alarm';
      final only = await HaleyHeadlessTurn().dispatchFromHome('show me my timers');
      expect(only['spoken'], 'I opened Clock, but it did not show its Timer tab; tap Timer there.');
      final stop = await HaleyHeadlessTurn().dispatchFromHome('start the stopwatch');
      expect(stop['spoken'], 'I opened Clock, but it did not show its Stopwatch tab; tap Stopwatch there. Tap Start.');
    });

    test('every "show" in Clock is said only after she has looked: there, elsewhere, or she cannot tell', () async {
      tab = 'Timer';
      expect((await HaleyHeadlessTurn().dispatchFromHome('show my alarms'))['spoken'], endsWith('Here are your alarms in the Clock app.'));
      expect(tab, 'Alarm');
      HaleyLanding.readForTest = () async => null; // screen control off
      expect((await HaleyHeadlessTurn().dispatchFromHome('show my timers'))['spoken'], 'I asked Clock to open your timers.');
    });

    test('"open clock" opens the same clock, with no question', () async {
      final out = await HaleyHeadlessTurn().dispatchFromHome('open clock');
      expect(out['spoken'], 'Opening your clock.');
      expect(did, ['launch MAIN zte.com.cn.alarmclock']);
    });

    test('a step that asks which app holds the rest, which carries on after the pick', () async {
      final turn = HaleyHeadlessTurn();
      final asked = await turn.dispatchFromHome('open notes and show me the timer');
      expect('${asked['spoken']}', startsWith('Did you mean Notes'));
      expect(did, isEmpty);
      final choices = (asked['choices'] as List).cast<String>();
      final out = await turn.dispatchFromHome(choices.last);
      expect(did, ['open com.beta.notes', 'launch SHOW_TIMERS', 'tap Timer']);
      expect('${out['spoken']}', contains('Here are your timers in the Clock app.'));
    });

    test('a stop said after the first step ends the rest, as a lock does', () async {
      final turn = HaleyHeadlessTurn();
      HaleyStandardCommands.intentLaunchForTest = (s) async {
        did.add('launch ${s.action.split('.').last}');
        // The owner says "stop" while the clock comes up.
        if (s.action.endsWith('.MAIN')) unawaited(turn.dispatchFromHome('stop'));
        return true;
      };
      final out = await turn.dispatchFromHome('open the clock app and show me the timer');
      expect(did, ['launch MAIN']);
      expect('${out['spoken']}', isNot(contains('timers')));
    });

    test('a stop said before the pick drops the rest of the request', () async {
      final turn = HaleyHeadlessTurn();
      final asked = await turn.dispatchFromHome('open notes and show me the timer');
      final choices = (asked['choices'] as List).cast<String>();
      await turn.dispatchFromHome('cancel that');
      await turn.dispatchFromHome('open notes');
      await turn.dispatchFromHome(choices.last);
      expect(did, isNot(contains('launch SHOW_TIMERS')));
    });

    test('stop words are told apart from requests', () {
      for (final w in ['stop', 'Stop.', 'cancel that', 'never mind', 'Haley, stop', 'stop listening']) {
        expect(HaleyHeadlessTurn.isStop(w), true, reason: w);
      }
      for (final w in ['stop the timer', 'cancel my alarm', 'open clock', 'stop the music']) {
        expect(HaleyHeadlessTurn.isStop(w), false, reason: w);
      }
    });

    test('an app named that was not offered is still the pick, and the rest carries on', () async {
      apps.add({'label': 'Keep', 'package': 'com.google.android.keep'});
      final turn = HaleyHeadlessTurn();
      await turn.dispatchFromHome('open notes and show me the timer');
      final out = await turn.dispatchFromHome('keep');
      expect(did, ['open com.google.android.keep', 'launch SHOW_TIMERS', 'tap Timer']);
      expect('${out['spoken']}', contains('Here are your timers in the Clock app.'));
    });

    test('words another of her routes takes whole are not sent to the screen', () async {
      final goals = <String>[];
      HaleyScreenGoal.canForTest = true;
      HaleyScreenGoal.runForTest = (goal, active) async {
        goals.add(goal);
        return 'Done.';
      };
      apps.add({'label': 'Spotify', 'package': 'com.spotify.music'});
      await HaleyHeadlessTurn().dispatchFromHome('open spotify and play my liked songs');
      expect(goals, isEmpty);
    });

    test('any other "open X and do Y" is one job in that app, done on the screen', () async {
      final goals = <String>[];
      HaleyScreenGoal.canForTest = true;
      HaleyScreenGoal.runForTest = (goal, active) async {
        goals.add(goal);
        return 'Done.';
      };
      final out = await HaleyHeadlessTurn().dispatchFromHome('open whatsapp and archive the top chat');
      expect(goals, ['open whatsapp and archive the top chat']);
      expect(out['spoken'], 'Done.');
    });

    test('without her online model the app still opens, and she says what was left', () async {
      HaleyScreenGoal.canForTest = false;
      final out = await HaleyHeadlessTurn().dispatchFromHome('open whatsapp and archive the top chat');
      expect(did, ['open com.whatsapp']);
      expect(out['spoken'], contains('did not do that part'));
    });
  });

  test('her screen: the clock and its timers, never "Did you mean Clock?"', () async {
    final jarvis = JarvisService.instance;
    await jarvis.processCommand('open the clock app and show me the timer', origin: JarvisTurnOrigin.ownerTyped)
        .timeout(const Duration(seconds: 20));
    expect(jarvis.lastJarvisSpeech, isNot(contains('Did you mean')));
    expect(did, ['launch MAIN zte.com.cn.alarmclock', 'launch SHOW_TIMERS', 'tap Timer']);
  });

  test('words her routes take whole stay whole', () {
    expect(HaleyMultiRequest.split('open the clock app and show me the timer'), ['open the clock app', 'show me the timer']);
    expect(HaleyMultiRequest.split('open youtube and search for lofi music'), isNull);
    expect(HaleyMultiRequest.split('open chrome and search for cats'), isNull);
    expect(HaleyMultiRequest.split('open whatsapp and archive the top chat'), isNull);
    expect(HaleyMultiRequest.split('open chrome and go to example.com'), isNull);
  });
}
