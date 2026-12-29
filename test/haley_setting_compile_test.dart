import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_learned_settings.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A switch flipped in the phone's Settings while teaching becomes one "set it" act that goes by
// its direct route, with the taps kept as the last way. The lift, the runner and the bridge are
// the real ones; only the phone is replaced.

const settings = 'com.android.settings';
const reading = 'learned:system/reading_mode';

List<Map<Object?, Object?>> taps(List<String> labels, {String package = settings}) =>
    [for (final l in labels) {'package': package, 'type': 'click', 'label': l}];

TaughtSkill taught({Map<String, Object?> before = const {reading: '0'}, Map<String, Object?> after = const {reading: '1'}, List<Map<Object?, Object?>>? events}) =>
    HaleySkillLift.lift(
      'reading mode on',
      events ?? taps(['Display', 'Reading mode']),
      before: SkillSnapshot(front: 'com.launcher', settings: before),
      after: SkillSnapshot(front: settings, settings: after),
      launchers: const {'com.launcher'},
      labels: const {settings: 'Settings'},
      settingLabels: const {reading: 'reading mode', 'route:dark_theme': 'Dark theme'},
    );

class Phone {
  Object? value = '0';
  bool readable = true;
  final did = <String>[];
  SkillSent Function(String name, Object value)? route;

  SkillPorts ports() => SkillPorts(
        wait: Duration.zero,
        launch: (p) async {
          did.add('open $p');
          return true;
        },
        front: () async => settings,
        media: () async => null,
        playFromSearch: (p, q) async => false,
        screenStep: (s) async {
          did.add('tap ${s['text']}');
          // The taps flip the switch, whatever it was.
          if (s['text'] == 'Reading mode') value = value == '1' ? '0' : '1';
          return const StepSeen(true);
        },
        pressKey: (k) async => true,
        setSetting: (n, v) async {
          did.add('app-set $n');
          return false;
        },
        readSetting: (n) async => readable ? value : null,
        settingRoute: route == null
            ? null
            : (n, v) async {
                final r = route!(n, v);
                if (r != SkillSent.unavailable) did.add('route $n=$v');
                if (r == SkillSent.done) value = v;
                return r;
              },
      );
}

void main() {
  setUp(() => HaleySettingBridge.builtForTest = true);
  tearDown(() => HaleySettingBridge.builtForTest = null);
  group('teaching', () {
    test('taps in Settings that changed one routed switch become one act, with the taps as its last way', () {
      final skill = taught();
      expect(skill.acts, hasLength(1));
      final act = skill.acts.single;
      expect((act.kind, act.params['name'], act.params['value']), ('setting', reading, '1'));
      expect(act.words, 'Set reading mode to 1');
      expect(act.params['steps'], [
        {'action': 'open', 'package': settings, 'label': 'Settings'},
        {'action': 'click_text', 'text': 'Display'},
        {'action': 'click_text', 'text': 'Reading mode'},
      ]);
    });

    test('a reviewed on/off switch is worded as turning it on or off', () {
      final skill = taught(before: const {'route:dark_theme': false}, after: const {'route:dark_theme': true}, events: taps(['Display', 'Dark theme']));
      expect(skill.acts.single.words, 'Turn Dark theme on');
    });

    test('two routed switches changed: the taps are kept as they were, nothing is folded', () {
      final skill = taught(
          before: const {reading: '0', 'route:dark_theme': false},
          after: const {reading: '1', 'route:dark_theme': true},
          events: taps(['Display', 'Reading mode', 'Dark theme']));
      expect([for (final a in skill.acts) a.kind], ['open_app', 'screen', 'setting', 'setting']);
    });

    test('a setting with no direct route is lifted exactly as before', () {
      final skill = taught(before: const {'brightness': 0.9}, after: const {'brightness': 0.2}, events: taps(['Display', 'Brightness']));
      expect([for (final a in skill.acts) a.kind], ['open_app', 'screen', 'setting']);
      expect(skill.acts.last.params.containsKey('steps'), isFalse);
    });

    test('taps in another app are not taken for the way to the switch', () {
      final skill = taught(events: [...taps(['Library'], package: 'org.videolan.vlc'), ...taps(['Display', 'Reading mode'])]);
      expect([for (final a in skill.acts) a.kind], ['open_app', 'screen', 'setting']);
      expect(skill.acts[0].params['package'], 'org.videolan.vlc');
      expect((skill.acts.last.params['steps'] as List), hasLength(3));
    });

    test('Settings in the middle of what was shown: the order shown is kept, nothing is folded', () {
      final skill = taught(events: [...taps(['Display', 'Reading mode']), ...taps(['Library'], package: 'org.videolan.vlc')]);
      expect([for (final a in skill.acts) a.kind], ['open_app', 'screen', 'open_app', 'screen', 'setting']);
      expect(skill.acts.last.params.containsKey('steps'), isFalse);
    });

    test('two visits to Settings with another app between them: nothing is folded', () {
      final skill = taught(events: [...taps(['Display']), ...taps(['Library'], package: 'org.videolan.vlc'), ...taps(['Display', 'Reading mode'])]);
      expect([for (final a in skill.acts) a.kind].where((k) => k == 'screen'), hasLength(3));
      expect(skill.acts.last.params.containsKey('steps'), isFalse);
    });

    test('a routed switch changed together with an unrouted setting: nothing is folded', () {
      final skill = taught(before: const {reading: '0', 'brightness': 0.9}, after: const {reading: '1', 'brightness': 0.2});
      expect([for (final a in skill.acts) a.kind], ['open_app', 'screen', 'setting', 'setting']);
    });

    test('a route that was read before and could not be read after: nothing is folded', () {
      final skill = taught(before: const {reading: '0', 'route:dark_theme': false}, after: const {reading: '1'});
      expect([for (final a in skill.acts) a.kind], ['open_app', 'screen', 'setting']);
      expect(skill.acts.last.params.containsKey('steps'), isFalse);
    });

    test('a routed switch that changed by itself, named neither in the request nor on a tap, is no act', () {
      // Dark theme flipped (a schedule, say) while the owner showed reading mode.
      final both = taught(before: const {reading: '0', 'route:dark_theme': false}, after: const {reading: '1', 'route:dark_theme': true});
      expect([for (final a in both.acts) if (a.kind == 'setting') a.params['name']], [reading]);
      expect(both.acts.single.params.containsKey('steps'), isTrue, reason: 'the one that was shown is still folded');
      // Only the unnamed one changed: the taps stay the skill, and no setting act is made of it.
      final other = taught(before: const {reading: '0', 'route:dark_theme': false}, after: const {reading: '0', 'route:dark_theme': true});
      expect([for (final a in other.acts) a.kind], ['open_app', 'screen']);
    });

    test('other names for the same switch count as naming it', () {
      expect(settingNamed('dark theme', 'turn on Dark mode'), isTrue);
      expect(settingNamed('Wi-Fi', 'tap WiFi'), isTrue);
      expect(settingNamed('Do Not Disturb', 'dnd on'), isTrue);
      expect(settingNamed('battery saver', 'turn on reading mode'), isFalse);
      expect(settingNamed(null, 'anything'), isFalse);
    });

    test('named means the whole name, asked for or tapped; not letters somewhere, and not "leave it alone"', () {
      expect(settingNamed('NFC', 'open the conference notes'), isFalse, reason: 'letters inside other words');
      expect(settingNamed('location', 'relocation settings'), isFalse);
      expect(settingNamed('Bluetooth', 'turn on dark mode but leave Bluetooth alone'), isFalse);
      expect(settingNamed('Bluetooth', "dark mode on, don't touch the Bluetooth"), isFalse);
      expect(settingNamed('Bluetooth', 'turn Bluetooth on'), isTrue);
      expect(settingNamed('dark theme', 'make it easier to read', ['Display', 'Dark theme']), isTrue, reason: 'the control that was tapped');
      expect(settingNamed('dark theme', 'make it easier to read', ['Display', 'Schedule dark theme for sunset to sunrise every day']), isFalse,
          reason: 'a long line that only mentions it is not the control');
      expect(settingNamed('Bluetooth', 'make it easier to read', ['Connected devices']), isFalse);
    });

    test('a private field typed on the way: nothing is folded', () {
      final skill = taught(events: [...taps(['Display']), {'package': settings, 'type': 'secret'}, ...taps(['Reading mode'])]);
      expect([for (final a in skill.acts) a.kind], contains('pause_for_owner'));
      expect(skill.acts.last.params.containsKey('steps'), isFalse);
    });
  });

  group('using it', () {
    test('the direct route sets it: one command, no taps, the app is not even opened', () async {
      final phone = Phone()..route = (n, v) => SkillSent.done;
      final skill = taught();
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect(r.ok, isTrue);
      expect(phone.did, ['route $reading=1']);
      expect(skill.acts.single.lastWay, SkillWay.shell);
    });

    test('already as asked: nothing is sent or tapped', () async {
      final phone = Phone()
        ..value = '1'
        ..route = (n, v) => SkillSent.done;
      final r = await HaleySkillRunner(phone.ports()).run(taught(), const {});
      expect(r.ok, isTrue);
      expect(phone.did, isEmpty);
    });

    test('the route cannot run now but the switch can be read: the taps are the backup, and next time the route is first again', () async {
      final phone = Phone()..route = (n, v) => SkillSent.unavailable;
      final skill = taught();
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect(r.ok, isTrue);
      expect(phone.did, ['open $settings', 'tap Display', 'tap Reading mode']);
      expect(phone.value, '1');
      // The route is back.
      final back = Phone()..route = (n, v) => SkillSent.done;
      await HaleySkillRunner(back.ports()).run(skill, const {});
      expect(back.did, ['route $reading=1'], reason: 'the screen did not become the habit');
    });

    test('the switch cannot be read: it is not tapped blind, and the run may be carried on later', () async {
      final phone = Phone()..readable = false;
      final r = await HaleySkillRunner(phone.ports()).run(taught(), const {});
      expect((r.ok, r.resumable), (false, true));
      expect(phone.did, isEmpty, reason: 'a blind tap could switch it the wrong way');
    });

    test('the app\'s own setter is never tried for a routed name', () async {
      final phone = Phone()..route = (n, v) => SkillSent.rejected;
      await HaleySkillRunner(phone.ports()).run(taught(), const {});
      expect(phone.did.where((d) => d.startsWith('app-set')), isEmpty);
    });

    test('a route the phone took whose value does not show is not followed by taps', () async {
      final phone = Phone();
      phone.route = (n, v) => SkillSent.done;
      final real = phone.ports();
      final ports = SkillPorts(
        wait: Duration.zero, launch: real.launch, front: real.front, media: real.media, playFromSearch: real.playFromSearch,
        screenStep: real.screenStep, pressKey: real.pressKey, setSetting: real.setSetting,
        readSetting: (n) async => '0',
        settingRoute: (n, v) async {
          phone.did.add('route');
          return SkillSent.done;
        },
      );
      final r = await HaleySkillRunner(ports).run(taught(), const {});
      expect((r.ok, r.unknown), (false, true));
      expect(phone.did, ['route']);
    });
  });

  group('the bridge', () {
    final tables = {'reading_mode': '0'};
    const fingerprint = 'nubia/NX769J/1:15/AQ3A/one:user/release-keys';
    Future<({String? out, bool sent})> send(String c) async {
      final w = c.split(' ');
      if (c == 'getprop ro.build.fingerprint') return (out: fingerprint, sent: true);
      if (c.startsWith('settings list')) return (out: w[2] == 'system' ? tables.entries.map((e) => '${e.key}=${e.value}').join('\n') : '', sent: true);
      if (c.startsWith('settings get')) return (out: tables[w[3]] ?? 'null', sent: true);
      if (c.startsWith('settings put')) {
        tables[w[3]] = w[4];
        return (out: '', sent: true);
      }
      return (out: 'Error', sent: true);
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({HaleyLearnedSettings.switchKey: true, HaleySettingBridge.gateKey: true});
      tables['reading_mode'] = '0';
    });

    Future<HaleySettingBridge> learnedAndProven() async {
      final bridge = HaleySettingBridge(send: send);
      final before = (await bridge.learned.look())!;
      tables['reading_mode'] = '1';
      await bridge.learned.note('reading mode', '', before, (await bridge.learned.look())!);
      await bridge.learned.trial((await bridge.learned.all()).single, '0', onValue: '1', shows: () async => true);
      return bridge;
    }

    test('only routes proven on this phone are read into a demonstration', () async {
      final bridge = HaleySettingBridge(send: send);
      expect((await bridge.readings()).values, isEmpty, reason: 'nothing proven: not one reviewed row is read');
      final proven = await learnedAndProven();
      final r = await proven.readings();
      expect(r.values, {reading: '0'});
      expect(r.labels, {reading: 'reading mode'});
    });

    test('a learned route is set and read through it; an unproven reviewed row is not sent', () async {
      final bridge = await learnedAndProven();
      expect(await bridge.set(reading, '1'), SettingSet.done);
      expect(await bridge.read(reading), '1');
      expect(await bridge.set('route:wifi', false), SettingSet.notSent);
      expect(await bridge.read('route:wifi'), isNull);
      expect(await bridge.set('brightness', 0.5), SettingSet.notSent);
    });

    test('with the owner\'s switch off the learned route is neither read nor set', () async {
      final bridge = await learnedAndProven();
      (await SharedPreferences.getInstance()).setBool(HaleyLearnedSettings.switchKey, false);
      expect((await bridge.readings()).values, isEmpty);
      expect(await bridge.set(reading, '1'), SettingSet.notSent);
    });
  });
}
