import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_learned_settings.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:private_agent/services/haley_shell.dart';
import 'package:private_agent/services/haley_switch_watch.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Faster routes learned by themselves. Taps go through the real ScreenAutomationService, the real
// watcher, bridge, store and shell client; the phone's two channels are the pretend part: a screen
// with switches that each follow one stored value, and the settings commands of Android.

const _adb = MethodChannel('haley/adb');
const _screen = MethodChannel('com.privateagent/accessibility');

class Phone {
  final tables = <String, Map<String, String>>{
    'system': {'reading_mode': '0', 'counter': '5', 'mirror': '0'},
    'secure': {'other': '0'},
    'global': {'wifi_scan_always': '0'},
  };

  /// What each switch on the screen really follows.
  String follows = 'system/reading_mode';
  String label = 'Reading mode', build = 'maker/phone/1:15/A/one:user/release-keys';
  String front = 'com.android.settings';
  bool connected = true, ignoresWrites = false;

  /// Runs with every tap on the switch, after it flipped.
  void Function()? also;
  final sent = <String>[];
  var taps = 0;

  String value(String id) => tables[id.split('/')[0]]![id.split('/')[1]]!;
  void store(String id, String v) => tables[id.split('/')[0]]![id.split('/')[1]] = v;
  bool get shown => value(follows) == '1';
  List<String> get puts => [for (final c in sent) if (c.startsWith('settings put')) c];
  int get looks => sent.where((c) => c.startsWith('settings list')).length;

  void install() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_adb, (call) async {
      if (call.method == 'connect') return connected;
      if (call.method != 'run') return null;
      final c = '${(call.arguments as Map)['command']}', w = c.split(' ');
      sent.add(c);
      if (c.startsWith('getprop')) return build;
      if (c.startsWith('settings list')) return tables[w[2]]!.entries.map((e) => '${e.key}=${e.value}').join('\n');
      if (c.startsWith('settings get')) return tables[w[2]]![w[3]] ?? 'null';
      if (c.startsWith('settings put')) {
        if (!ignoresWrites) tables[w[2]]![w[3]] = w[4];
        return '';
      }
      return 'Error';
    });
    Map<String, Object> node(int i, String text, String cls, int l, int r, {bool click = false, bool? on}) => {
          'index': i, 'text': text, 'contentDescription': '', 'className': cls, 'viewId': '', 'isClickable': click,
          'isEditable': false, 'isScrollable': false, 'isCheckable': on != null, 'isChecked': on ?? false, 'isEnabled': true,
          'left': l, 'top': 100, 'right': r, 'bottom': 200, 'centerX': (l + r) ~/ 2, 'centerY': 150,
        };
    m.setMockMethodCallHandler(_screen, (call) async {
      switch (call.method) {
        case 'frontPackage':
          return front;
        case 'dumpScreen':
          return [
            node(0, '', 'LinearLayout', 0, 1000, click: true),
            node(1, label, 'TextView', 20, 600),
            node(2, shown ? 'On' : 'Off', 'Switch', 850, 980, on: shown),
          ];
        case 'clickAt':
          taps++;
          store(follows, shown ? '0' : '1');
          also?.call();
          return true;
        case 'isServiceEnabled':
          return true;
      }
      return null;
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Phone phone;
  late bool locked;
  late List<String> goals;
  late HaleySettingBridge bridge;

  void start() {
    bridge = HaleySettingBridge(send: HaleyShell.send);
    bridge.learned.settle = Duration.zero;
    HaleySwitchWatch.instance = HaleySwitchWatch(
        bridge: bridge,
        pause: const Duration(milliseconds: 1),
        locked: () => () => locked,
        byScreen: (g) async {
          goals.add(g);
          return true;
        });
  }

  setUp(() {
    HaleySettingBridge.builtForTest = true;
    SharedPreferences.setMockInitialValues({});
    phone = Phone()..install();
    locked = false;
    goals = [];
    start();
  });
  tearDown(() {
    HaleySettingBridge.builtForTest = null;
    HaleySwitchWatch.instance = HaleySwitchWatch();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_adb, null);
    m.setMockMethodCallHandler(_screen, null);
  });

  Future<bool> tap() async {
    await ScreenAutomationService.instance.dumpScreen();
    return ScreenAutomationService.instance.clickText(phone.label);
  }

  Future<String?> say(String s, {bool inApp = true}) async =>
      await HaleySwitchWatch.instance.didNotWork(s, inApp: inApp) ?? await HaleySwitchWatch.instance.answer(s, inApp: inApp);

  Future<void> learnIt() async {
    await tap();
    await tap();
    expect(bridge.learned.takeNews(), "I found a faster way for reading mode. I'll use it from now on.");
    phone.sent.clear();
    phone.taps = 0;
  }

  test('1: on by default; one value moved, proven on the second use in place of the tap, one command after that', () async {
    expect(await tap(), isTrue);
    expect((phone.taps, phone.puts.join('; ')), (1, ''), reason: 'the first time is the usual tap');
    expect((await bridge.learned.all()).single.proven, isFalse);
    expect(bridge.learned.takeNews(), isNull);

    expect(await tap(), isTrue);
    expect(phone.taps, 1, reason: 'the second time the value did it');
    expect(phone.puts, ['settings put system reading_mode 0']);
    expect(phone.shown, isFalse);
    final row = (await bridge.learned.all()).single;
    expect((row.label, row.on, row.off, row.proven), ('Reading mode', '1', '0', true));
    expect(bridge.learned.takeNews(), "I found a faster way for reading mode. I'll use it from now on.");
    expect(bridge.learned.takeNews(), isNull, reason: 'said once');

    phone.sent.clear();
    expect(await say('Turn on reading mode.'), 'Reading mode is on.');
    expect((phone.taps, phone.puts.join('; ')), (1, 'settings put system reading_mode 1'));
    expect(phone.looks, 0);
    expect(await say('please switch reading mode on'), 'Reading mode is already on.');
    expect(await say('turn off the lights'), isNull);
  });

  test('the owner flips it by hand: noted without a word, so the first time she is asked she uses the faster way', () async {
    final w = HaleySwitchWatch.instance;
    phone.also = () => phone.store('system/counter', '${int.parse(phone.value('system/counter')) + 1}');
    await w.paged();
    await w.handTapped(915, 150); // nothing flipped
    expect(await bridge.learned.all(), isEmpty);
    phone.store(phone.follows, '1');
    await w.handTapped(915, 150);
    expect((await bridge.learned.all()).single.id, phone.follows);
    expect((await bridge.learned.all()).single.on, '1');
    expect((phone.puts.length, phone.taps), (0, 0));
    await tap();
    expect((phone.puts.length, phone.taps, phone.shown), (1, 0, false));
    // In another app nothing is looked at.
    final looks = phone.looks;
    phone.front = 'com.chat.app';
    await w.handTapped(915, 150);
    expect(phone.looks, looks);
  });

  test('2: two values moved: narrowed on the second use, proven on the third', () async {
    phone.also = () => phone.store('secure/other', '1');
    await tap();
    expect(await bridge.learned.all(), hasLength(2));
    phone.also = null;
    await tap();
    expect((phone.taps, phone.puts.join('; ')), (2, ''));
    expect((await bridge.learned.all()).single.name, 'reading_mode');
    await tap();
    expect((phone.taps, phone.puts.join('; ')), (2, 'settings put system reading_mode 1'));
    expect((await bridge.learned.all()).single.proven, isTrue);
  });

  test('3: the switch does not follow: the value goes back, the tap is made, and it is never tried again', () async {
    // The switch follows something Haley may not learn; only its mirror is seen moving.
    phone
      ..follows = 'global/wifi_scan_always'
      ..label = 'Scanning';
    phone.also = () => phone.store('system/mirror', phone.value(phone.follows));
    await tap();
    expect((await bridge.learned.all()).single.name, 'mirror');
    phone.also = null;
    expect(await tap(), isTrue);
    expect(phone.puts, ['settings put system mirror 0', 'settings put system mirror 1'], reason: 'tried, and put back');
    expect((phone.taps, phone.shown), (2, false), reason: 'what was asked is done all the same');
    expect(bridge.learned.takeNews(), isNull);
    for (var i = 0; i < 3; i++) {
      await tap();
    }
    expect(phone.puts, hasLength(2));
    expect(phone.taps, 5);
  });

  test('4: a value that changes by itself at the same time is not learned, nor a clock', () async {
    phone.tables['system']!['last_seen'] = '1797056254';
    phone.also = () => phone
      ..store('system/counter', '${int.parse(phone.value('system/counter')) + 1}')
      ..store('system/last_seen', '${int.parse(phone.value('system/last_seen')) + 60}');
    for (var i = 0; i < 3; i++) {
      await tap();
    }
    final row = (await bridge.learned.all()).single;
    expect((row.name, row.proven), ('reading_mode', true));
    expect(phone.puts.where((c) => !c.contains('reading_mode')), isEmpty);
  });

  test('5: a blocked family is never noted, and neither is a switch on the built-in list', () async {
    phone
      ..follows = 'global/wifi_scan_always'
      ..label = 'Scanning';
    for (var i = 0; i < 4; i++) {
      await tap();
    }
    expect(await bridge.learned.all(), isEmpty);
    expect(phone.puts, isEmpty);
    phone.sent.clear();
    phone
      ..follows = 'system/reading_mode'
      ..label = 'Dark theme';
    await tap();
    expect(phone.looks, 0);
  });

  test('6: with the phone locked nothing is written, by tap or by word', () async {
    await tap();
    locked = true;
    phone.sent.clear();
    await tap();
    expect((phone.taps, phone.sent.join('; ')), (2, ''));
    locked = false;
    await tap();
    expect((await bridge.learned.all()).single.proven, isTrue);
    phone.sent.clear();
    locked = true;
    expect(await say('turn off reading mode'), startsWith('Unlock the phone'));
    expect(phone.puts, isEmpty);
  });

  test('7: either switch off: no table is read at all, the tap is made', () async {
    for (final key in [HaleyLearnedSettings.switchKey, HaleySettingBridge.gateKey]) {
      SharedPreferences.setMockInitialValues({key: false});
      await tap();
      await tap();
      expect(phone.sent, isEmpty, reason: key);
      expect(await bridge.learned.all(), isEmpty);
    }
    expect(phone.taps, 4);
  });

  test('outside the phone\'s Settings, or with the shell away, a tap is only a tap', () async {
    phone.front = 'org.example.player';
    await tap();
    phone
      ..front = 'com.android.settings'
      ..connected = false;
    await tap();
    expect((phone.taps, phone.sent.join('; ')), (2, ''));
  });

  test('8: later the phone reads back something else: the way is dropped, said so, and the screen is used', () async {
    await learnIt();
    phone.ignoresWrites = true;
    expect(await say('turn on reading mode'), isNull, reason: 'the screen does it now');
    expect(bridge.learned.takeNews(), 'The fast way for reading mode stopped working, so I used the screen.');
    expect((await bridge.learned.all()).single.screenOnly, isTrue);
    phone.sent.clear();
    expect(await tap(), isTrue);
    expect((phone.taps, phone.puts.join('; '), phone.shown), (1, '', true));
  });

  test('"that didn\'t work" right after: the value goes back, the way is dropped and the screen does it', () async {
    await learnIt();
    await say('turn on reading mode');
    expect(await say('That didn\'t work.'), 'The fast way for reading mode stopped working, so I used the screen.');
    expect(goals, ['turn on reading mode']);
    expect(phone.value('system/reading_mode'), '0', reason: 'the screen starts from what the switch showed');
    expect((await bridge.learned.all()).single.screenOnly, isTrue);
    expect(await say('that didn\'t work'), isNull, reason: 'nothing fast was done just before');
  });

  test('"it didn\'t work" after something else was said is not about the switch', () async {
    await learnIt();
    await say('turn on reading mode');
    expect(await say('what time is it'), isNull);
    expect(await say('it didn\'t work'), isNull);
    expect((await bridge.learned.all()).single.proven, isTrue);
  });

  test('9: after an Android update the screen is used and it is learned again', () async {
    await learnIt();
    phone.build = 'maker/phone/1:16/B/two:user/release-keys';
    start();
    expect(await say('turn on reading mode'), isNull);
    expect(await bridge.set('learned:system/reading_mode', '1'), SettingSet.notSent);
    expect(phone.puts, isEmpty);
    await tap();
    expect((phone.taps, phone.puts.join('; ')), (1, ''));
    await tap();
    expect(phone.puts, hasLength(1));
    expect(await say('turn on reading mode'), 'Reading mode is on.');
  });

  test('a demonstration by the owner teaches too, and the skill becomes one command once it is proven', () async {
    final watch = HaleySwitchWatch.instance;
    await watch.recording();
    phone.store(phone.follows, '1');
    final events = [
      {'package': 'com.android.settings', 'type': 'click', 'label': 'Display'},
      {'package': 'com.android.settings', 'type': 'click', 'label': 'Reading mode'},
    ];
    final skill = HaleySkillLift.lift('bedtime', events, labels: const {'com.android.settings': 'Settings'});
    await watch.recorded(events, skill);
    expect(await watch.condense(skill), isFalse, reason: 'not proven yet');
    final kept = TaughtSkill.fromJson((jsonDecode(jsonEncode(skill.toJson())) as Map).cast<String, Object?>());
    await tap();
    expect(await watch.condense(kept), isTrue);
    final act = kept.acts.single;
    expect((act.kind, act.params['name'], act.params['value']), ('setting', 'learned:system/reading_mode', '1'));
    expect(act.params['steps'], hasLength(3));
  });

  test('every tap in the app goes through the watcher', () {
    final others = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final s = f.readAsStringSync();
      if (!RegExp(r'''['"](?:clickAt|clickText|clickNode)['"]|input (?:touchscreen )?tap ''').hasMatch(s)) continue;
      if (f.path.endsWith('screen_automation_service.dart')) {
        expect(RegExp(r"'clickAt'").allMatches(s), hasLength(1));
        expect(s, matches(RegExp(r"HaleySwitchWatch\.instance\.tap\([^;]*'clickAt'")));
      } else {
        others.add(f.path);
      }
    }
    expect(others, isEmpty, reason: 'a new way to tap the screen: send it through ScreenAutomationService.clickAt');
  });
}
