import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_shell.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The order of ways and what each outcome allows next. The phone is the only thing replaced
// here (SkillPorts is the phone); the runner, the acts and the store are the real ones.

/// A pretend phone whose every answer is set by the test.
class Phone {
  String? front;
  final settings = <String, Object?>{};
  final did = <String>[];
  bool launchOk = true, setOk = true, screenOk = true;

  /// What the shell does with a command; null means no shell is connected.
  ({String? out, bool sent}) Function(String command)? shell;
  DateTime clock = DateTime(2026, 12, 11, 12);
  int failScreenAfter = 1 << 30;

  SkillPorts ports() => SkillPorts(
        wait: Duration.zero,
        now: () => clock,
        launch: (p) async {
          did.add('launch $p');
          if (launchOk) front = p;
          return launchOk;
        },
        front: () async => front,
        media: () async => null,
        playFromSearch: (p, q) async => false,
        screenStep: (s) async {
          did.add('screen ${s['action']} ${s['text'] ?? ''}'.trim());
          return StepSeen(screenOk && did.where((d) => d.startsWith('screen')).length <= failScreenAfter);
        },
        pressKey: (k) async {
          did.add('key $k');
          return screenOk;
        },
        setSetting: (n, v) async {
          did.add('set $n');
          if (setOk) settings[n] = v;
          return setOk;
        },
        readSetting: (n) async => settings[n],
        send: shell == null
            ? null
            : (c) async {
                final r = shell!(c);
                if (r.sent) did.add('shell ${c.split(' ').first}');
                return r;
              },
      );
}

TaughtSkill openMaps() => TaughtSkill(id: 'm', name: 'open maps', acts: [SkillAct('open_app', {'package': 'com.maps', 'label': 'Maps'})]);
TaughtSkill dim() => TaughtSkill(id: 'd', name: 'dim the screen', acts: [SkillAct('setting', {'name': 'brightness', 'value': 0.2})]);
const sentOk = (out: 'ok', sent: true);
const notSent = (out: null, sent: false);
const noAnswer = (out: null, sent: true);

/// A player whose answers the test sets: [state] is what the media session shows at each look.
SkillPorts player(List<String> did, Map<String, Object?>? Function(int look, int askedAt) state,
    {bool playOk = true, String? Function()? front}) {
  var looks = 0, askedAt = -1;
  return SkillPorts(
    wait: Duration.zero,
    launch: (p) async {
      did.add('launch');
      return true;
    },
    front: () async => front == null ? 'org.videolan.vlc' : front(),
    media: () async => state(++looks, askedAt),
    playFromSearch: (p, q) async {
      did.add('play "$q"');
      askedAt = looks;
      return playOk;
    },
    screenStep: (s) async {
      did.add('screen ${s['text']}');
      return const StepSeen(true);
    },
    pressKey: (k) async {
      did.add('key $k');
      return true;
    },
    setSetting: (n, v) async => false,
    readSetting: (n) async => null,
    send: (c) async {
      did.add('shell');
      return sentOk;
    },
    shortcutSent: (label, package) async {
      did.add('shortcut $label');
      return SkillSent.done;
    },
  );
}

TaughtSkill play(String item, {String? shortcut}) => TaughtSkill(id: 'p', name: 'play $item in VLC', acts: [
      SkillAct('play_media', {
        'package': 'org.videolan.vlc',
        'query': item,
        'shown': item,
        if (shortcut != null) 'shortcut': shortcut,
        'steps': [{'action': 'click_text', 'text': item}],
      }),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('order', () {
    test('a run with the shell down does not change the order: the strongest way is first again', () async {
      final skill = dim();
      // Run 1: the app itself may not set it, no shell is connected, so nothing can do it.
      final down = Phone()..setOk = false;
      expect((await HaleySkillRunner(down.ports()).run(skill, const {})).ok, isFalse);
      // Run 2: the shell is back. It is used; the screen was never preferred.
      final back = Phone()..setOk = false;
      back.shell = (c) {
        back.settings['brightness'] = 0.2;
        return sentOk;
      };
      final r = await HaleySkillRunner(back.ports()).run(skill, const {});
      expect(r.ok, isTrue);
      expect(back.did, ['set brightness', 'shell settings']);
      expect(r.steps.single.way, SkillWay.shell);
      // Run 3: the direct way works again and is tried first.
      final fine = Phone();
      await HaleySkillRunner(fine.ports()).run(skill, const {});
      expect(fine.did, ['set brightness']);
    });

    test('a skill saved with the old "worked last goes first" order loads in the fixed order', () {
      final old = SkillAct.fromJson({
        'kind': 'open_app', 'params': {'package': 'com.maps', 'label': 'Maps'},
        'ways': ['screen', 'shell', 'direct'], 'lastWay': 'screen',
      });
      expect(old.ways, [SkillWay.direct, SkillWay.shell, SkillWay.screen]);
      expect(old.lastWay, SkillWay.screen);
      // A way the owner's skill never had is not added, and a kind's own order is kept.
      expect(SkillAct.fromJson({'kind': 'key', 'params': {'name': 'home'}, 'ways': ['shell', 'screen']}).ways, [SkillWay.screen, SkillWay.shell]);
      expect(SkillAct.fromJson({'kind': 'open_app', 'params': <String, Object?>{}, 'ways': ['screen']}).ways, [SkillWay.screen]);
      final again = SkillAct.fromJson(jsonDecode(jsonEncode(old.toJson())) as Map<String, Object?>);
      expect(again.ways, old.ways);
    });

    test('a way that is only unavailable is never marked against', () async {
      final skill = openMaps();
      final phone = Phone()
        ..launchOk = false
        ..front = 'com.launcher';
      phone.shell = (c) => notSent; // the link dropped after it was found ready
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect(r.ok, isFalse, reason: 'the tap went out but Maps never came to the front');
      expect(skill.acts.single.fails.keys, isNot(contains(SkillWay.shell)));
      expect(phone.did, ['launch com.maps', 'key home', 'screen click_text Maps']);
    });

    test('three real failures in a row put a way after the others; one success or a day restores it', () async {
      final skill = openMaps();
      final act = skill.acts.single;
      final phone = Phone()..launchOk = false;
      phone.shell = (c) {
        phone.front = 'com.maps';
        return sentOk;
      };
      for (var i = 0; i < 3; i++) {
        phone
          ..front = null
          ..did.clear();
        expect((await HaleySkillRunner(phone.ports()).run(skill, const {})).ok, isTrue);
        expect(phone.did, ['launch com.maps', 'shell monkey']);
      }
      expect(act.fails[SkillWay.direct], 3);
      phone
        ..front = null
        ..did.clear();
      await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect(phone.did, ['shell monkey'], reason: 'the way that keeps failing is no longer tried first');

      // It survives saving and loading.
      final loaded = SkillAct.fromJson(jsonDecode(jsonEncode(act.toJson())) as Map<String, Object?>);
      expect(loaded.tryOrder(phone.clock).first, SkillWay.shell);

      // A day later it gets its place back.
      phone.clock = phone.clock.add(const Duration(hours: 25));
      expect(act.tryOrder(phone.clock).first, SkillWay.direct);
      expect(act.fails, isEmpty);
    });

    test('a refusal for lack of a right is not counted as the way failing', () async {
      final skill = dim();
      final phone = Phone()..setOk = false;
      phone.shell = (c) => (out: 'Security exception: Permission denied', sent: true);
      for (var i = 0; i < 4; i++) {
        await HaleySkillRunner(phone.ports()).run(skill, const {});
      }
      expect(skill.acts.single.fails[SkillWay.shell], isNull);
    });
  });

  group('a command that was sent and never answered', () {
    test('counts as done when the result can be read and is there', () async {
      final phone = Phone()..setOk = false;
      phone.shell = (c) {
        phone.settings['brightness'] = 0.2; // it did land
        return noAnswer;
      };
      final r = await HaleySkillRunner(phone.ports()).run(dim(), const {});
      expect(r.ok, isTrue);
      expect(r.steps.single.way, SkillWay.shell);
    });

    test('is never followed by another way, and is said honestly', () async {
      final phone = Phone()..launchOk = false;
      phone.shell = (c) => noAnswer;
      final skill = openMaps();
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect(r.ok, isFalse);
      expect(r.unknown, isTrue);
      expect(r.stoppedAt, 0);
      expect(r.spoken, contains('never heard back'));
      expect(phone.did.where((d) => d.startsWith('screen') || d.startsWith('key')), isEmpty, reason: 'tapping now could open it twice');
      expect(skill.acts.single.fails[SkillWay.shell], isNull, reason: 'no answer is not a failure of the way');
    });

    test('stops an act that has nothing to read back', () async {
      final phone = Phone()..shell = (c) => noAnswer;
      final skill = TaughtSkill(id: 'k', name: 'two', acts: [
        SkillAct('shell', {'command': 'input keyevent KEYCODE_ENTER'}),
        SkillAct('open_app', {'package': 'com.maps', 'label': 'Maps'}),
      ]);
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect((r.ok, r.unknown, r.stoppedAt), (false, true, 0));
      expect(phone.did, ['shell input'], reason: 'the next step is not started on top of an unknown one');
    });
  });

  group('no double action', () {
    test('what is already as asked is not sent at all', () async {
      final phone = Phone()..settings['brightness'] = 0.2;
      final r = await HaleySkillRunner(phone.ports()).run(dim(), const {});
      expect(r.ok, isTrue);
      expect(phone.did, isEmpty);
      expect(r.steps.single.note, 'already so');
    });

    test('a setting the phone took but that does not show is not set again another way', () async {
      // The shell took the command; the owner then put the value back by hand, or it is late.
      final phone = Phone()..setOk = false;
      phone.settings['brightness'] = 0.9;
      phone.shell = (c) => sentOk;
      final skill = TaughtSkill(id: 'd', name: 'dim', acts: [
        SkillAct('setting', {'name': 'brightness', 'value': 0.2, 'steps': [{'action': 'click_text', 'text': 'Brightness'}]}),
      ]);
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect((r.ok, r.unknown, r.resumable), (false, true, false));
      expect(phone.did, ['set brightness', 'shell settings'], reason: 'no screen step on top of a command the phone took');
      expect(skill.acts.single.lastWay, isNull);
    });

  });

  group('a way the phone took', () {
    test('is not followed by another way when the act could then happen twice', () async {
      // A home-screen shortcut: the phone said it started, yet the home screen is still in front.
      final phone = Phone()..front = 'com.launcher';
      final real = phone.ports();
      final ports = SkillPorts(
        wait: Duration.zero, launch: real.launch, front: real.front, media: real.media, playFromSearch: real.playFromSearch,
        screenStep: real.screenStep, pressKey: real.pressKey, setSetting: real.setSetting, readSetting: real.readSetting,
        shortcutSent: (label, package) async {
          phone.did.add('start $label');
          return SkillSent.done;
        },
      );
      final skill = TaughtSkill(id: 'h', name: 'gym', acts: [SkillAct('shortcut', {'label': 'Gym', 'home': 'com.launcher'})]);
      final r = await HaleySkillRunner(ports).run(skill, const {});
      expect((r.ok, r.unknown, r.resumable), (false, true, false));
      expect(r.spoken, contains('the phone took it'));
      expect(phone.did, ['start Gym'], reason: 'it is not also tapped on the home screen');
    });

    test('a player that accepts the request and starts a moment later is not asked a second way', () async {
      const vlc = 'org.videolan.vlc';
      final did = <String>[];
      var reads = 0, acceptedAt = -1;
      final ports = SkillPorts(
        wait: Duration.zero,
        launch: (p) async => true,
        front: () async => vlc,
        // Playing shows only on the fourth look after the request was accepted.
        media: () async {
          reads++;
          return acceptedAt >= 0 && reads >= acceptedAt + 4 ? {'package': vlc, 'title': 'Blue Train', 'playing': true} : null;
        },
        playFromSearch: (p, q) async {
          did.add('play "$q"');
          acceptedAt = reads;
          return true;
        },
        screenStep: (s) async {
          did.add('screen ${s['text']}');
          return const StepSeen(true);
        },
        pressKey: (k) async {
          did.add('key $k');
          return true;
        },
        setSetting: (n, v) async => false,
        readSetting: (n) async => null,
        send: (c) async {
          did.add('shell');
          return sentOk;
        },
      );
      final skill = TaughtSkill(id: 'p', name: 'play Blue Train in VLC', acts: [
        SkillAct('play_media', {'package': vlc, 'query': 'Blue Train', 'shown': 'Blue Train', 'steps': [{'action': 'click_text', 'text': 'Blue Train'}]}),
      ]);
      final r = await HaleySkillRunner(ports).run(skill, const {});
      expect(r.ok, isTrue);
      expect(did, ['play "Blue Train"'], reason: 'neither the shell nor the taps started it again');
    });

    test('an app the phone opened and the owner then left is not opened a second time', () async {
      final phone = Phone()..front = 'com.launcher';
      final real = phone.ports();
      final ports = SkillPorts(
        wait: Duration.zero, front: real.front, media: real.media, playFromSearch: real.playFromSearch,
        screenStep: real.screenStep, pressKey: real.pressKey, setSetting: real.setSetting, readSetting: real.readSetting,
        // The phone starts it; by the time Haley looks the owner has pressed Home.
        launch: (p) async {
          phone.did.add('launch $p');
          return true;
        },
        send: (c) async {
          phone.did.add('shell');
          return sentOk;
        },
      );
      final skill = openMaps();
      final r = await HaleySkillRunner(ports).run(skill, const {});
      expect((r.ok, r.unknown), (false, true));
      expect(phone.did, ['launch com.maps'], reason: 'neither the shell nor a tap opens it against the owner');
    });

    test('a player that starts only after Haley stopped looking is still not started another way', () async {
      final did = <String>[];
      // It took the request; nothing plays during all of Haley's looks.
      final r = await HaleySkillRunner(player(did, (look, askedAt) => null)).run(play('Blue Train'), const {});
      expect((r.ok, r.unknown, r.resumable), (false, true, false));
      expect(did, ['play "Blue Train"'], reason: 'a second start could restart it or replace the queue');
    });

    test('what was already playing in that app is not taken for a short-named item', () async {
      final did = <String>[];
      const old = {'package': 'org.videolan.vlc', 'title': 'So What', 'artist': 'Miles Davis', 'playing': true};
      final skill = play('Up');
      final r = await HaleySkillRunner(player(did, (look, askedAt) => old)).run(skill, const {});
      expect(r.ok, isFalse);
      expect(skill.acts.single.lastWay, isNull);
      expect(did, ['play "Up"']);
    });

    test('a short-named item that does start is seen', () async {
      final did = <String>[];
      final r = await HaleySkillRunner(player(
              did, (look, askedAt) => askedAt < 0 ? null : {'package': 'org.videolan.vlc', 'title': 'Up', 'artist': 'Cardi B', 'playing': true}))
          .run(play('Up'), const {});
      expect(r.ok, isTrue);
      expect(r.spoken, startsWith('Done'));
    });

    test('a shortcut with the old item still playing is not called started', () async {
      final did = <String>[];
      const old = {'package': 'org.videolan.vlc', 'title': 'So What', 'playing': true};
      final r = await HaleySkillRunner(player(did, (look, askedAt) => old)).run(play('Road Trip', shortcut: 'Road Trip'), const {});
      expect((r.ok, r.unknown), (false, true));
      expect(did, ['shortcut Road Trip']);
    });

    test('a shortcut that starts something the player names as asked is done; under another name it is started, not confirmed', () async {
      Map<String, Object?>? Function(int, int) now(String album) =>
          (look, askedAt) => look == 1 ? null : {'package': 'org.videolan.vlc', 'title': 'Track 1', 'album': album, 'playing': true};
      final named = await HaleySkillRunner(player([], now('Road Trip'))).run(play('Road Trip', shortcut: 'Road Trip'), const {});
      expect((named.ok, named.seen), (true, true));
      expect(named.spoken, startsWith('Done'));
      final did = <String>[];
      final skill = play('Road Trip', shortcut: 'Road Trip');
      final other = await HaleySkillRunner(player(did, now('Summer 2019'))).run(skill, const {});
      expect((other.ok, other.seen), (true, false));
      expect(other.spoken, contains('could not see the result'));
      expect(did, ['shortcut Road Trip'], reason: 'nothing else is started on top');
      expect(skill.acts.single.lastWay, isNull);
    });

    test('a player that names nothing is carried on from but never counted as seen', () async {
      final did = <String>[];
      final skill = play('Blue Train');
      final r = await HaleySkillRunner(
              player(did, (look, askedAt) => askedAt < 0 ? null : {'package': 'org.videolan.vlc', 'title': '', 'playing': true}))
          .run(skill, const {});
      expect(r.ok, isTrue);
      expect(r.spoken, allOf(startsWith('I ran the steps'), contains('could not see the result'), contains('Play Blue Train')));
      expect(r.seen, isFalse);
      expect(r.steps.single.note, 'not checked');
      expect(skill.acts.single.lastWay, isNull, reason: 'not learned as a way that works');
      expect(did, ['play "Blue Train"']);
    });

    test('an app start that cannot be read is run, said plainly and not learned', () async {
      final phone = Phone();
      final real = phone.ports();
      final ports = SkillPorts(
        wait: Duration.zero, launch: real.launch, front: () async => null, media: real.media, playFromSearch: real.playFromSearch,
        screenStep: real.screenStep, pressKey: real.pressKey, setSetting: real.setSetting, readSetting: real.readSetting,
      );
      final skill = openMaps();
      final r = await HaleySkillRunner(ports).run(skill, const {});
      expect(r.ok, isTrue);
      expect(r.spoken, isNot(startsWith('Done')));
      expect(skill.acts.single.lastWay, isNull);
    });

    test('recorded taps are not made when another app is seen in front', () async {
      // The app was started, but a chooser is what is really in front.
      final phone = Phone()..front = 'android';
      final skill = TaughtSkill(id: 't', name: 'x', acts: [
        SkillAct('screen', {'package': 'com.maps', 'steps': [{'action': 'click_text', 'text': 'Delete'}]}),
      ]);
      final r = await HaleySkillRunner(phone.ports()).run(skill, const {});
      expect(r.ok, isFalse);
      expect(phone.did, isEmpty, reason: 'no tap on the wrong screen');
      // In the right app they are made as before.
      final right = Phone()..front = 'com.maps';
      expect((await HaleySkillRunner(right.ports()).run(skill, const {})).ok, isTrue);
      expect(right.did, ['screen click_text Delete']);
    });

    test('a stop while the phone is settling is never reported as done or learned as a success', () async {
      final phone = Phone();
      var stop = false;
      final real = phone.ports();
      final ports = SkillPorts(
        wait: Duration.zero, launch: real.launch, media: real.media, playFromSearch: real.playFromSearch,
        screenStep: real.screenStep, pressKey: real.pressKey, setSetting: real.setSetting, readSetting: real.readSetting,
        // The owner says stop while the result is being read.
        front: () async {
          if (phone.did.isNotEmpty) stop = true;
          return phone.front;
        },
      );
      final skill = openMaps();
      phone.front = 'com.launcher';
      final r = await HaleySkillRunner(ports).run(skill, const {}, cancelled: () => stop);
      expect(r.ok, isFalse);
      expect(r.spoken, startsWith('Stopped.'));
      expect(r.resumable, isFalse);
      expect(skill.acts.single.lastWay, isNull);
    });
  });

  group('what may be carried on later', () {
    test('only a run that stopped before anything of the unfinished act was sent', () async {
      // Needs the shell, which is not there: nothing was sent, so it may be carried on.
      final none = Phone();
      final needsShell = TaughtSkill(id: 'n', name: 'n', acts: [
        SkillAct('open_app', {'package': 'com.maps', 'label': 'Maps'}),
        SkillAct('shell', {'command': 'cmd statusbar expand-settings'}),
      ]);
      final a = await HaleySkillRunner(none.ports()).run(needsShell, const {});
      expect((a.ok, a.stoppedAt, a.resumable, a.unknown), (false, 1, true, false));

      // Part of a screen step was done: never carried on.
      final half = Phone()..failScreenAfter = 1;
      final taps = TaughtSkill(id: 't', name: 't', acts: [
        SkillAct('screen', {'package': 'a.b', 'steps': [{'action': 'click_text', 'text': 'One'}, {'action': 'click_text', 'text': 'Two'}]}),
      ]);
      expect((await HaleySkillRunner(half.ports()).run(taps, const {})).resumable, isFalse);

      // Every act done but the end check failed: there is no act to carry on from.
      final quiet = Phone();
      final played = TaughtSkill(id: 'e', name: 'e', acts: [SkillAct('open_app', {'package': 'com.maps', 'label': 'Maps'})], outcome: {'media': {'package': 'com.maps', 'title': 'x'}});
      final e = await HaleySkillRunner(quiet.ports()).run(played, const {});
      expect((e.ok, e.stoppedAt, e.resumable), (false, null, false));

      // The owner's stop, and a private field.
      final s = await HaleySkillRunner(Phone().ports()).run(needsShell, const {}, cancelled: () => true);
      expect(s.resumable, isFalse);
      final secret = TaughtSkill(id: 'x', name: 'x', acts: [SkillAct('pause_for_owner', {'package': 'a.b'})]);
      expect((await HaleySkillRunner(Phone().ports()).run(secret, const {})).resumable, isFalse);
    });
  });

  group("Haley's shell", () {
    const adb = MethodChannel('haley/adb');
    List<String> fakeAdb({required bool connected, String? Function(String command)? run}) {
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(adb, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'connect' => connected,
          'run' => run?.call('${(call.arguments as Map)['command']}'),
          _ => null,
        };
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(adb, null));
      return calls;
    }

    test('with the owner\'s switch off nothing is sent and the shell is not even asked', () async {
      SharedPreferences.setMockInitialValues({HaleyShell.switchKey: false});
      final calls = fakeAdb(connected: true, run: (c) => 'x');
      expect(await HaleyShell.send('echo hi'), (out: null, sent: false));
      expect(calls, isEmpty);
    });

    test('no shell connected means not sent, and no "shell is off" notice is raised', () async {
      SharedPreferences.setMockInitialValues({});
      final calls = fakeAdb(connected: false);
      expect(await HaleyShell.send('echo hi'), (out: null, sent: false));
      expect(calls, ['connect'], reason: 'neither run nor tellOff');
    });

    test('a connected shell that never answers is "sent", not "nothing ran"', () async {
      SharedPreferences.setMockInitialValues({});
      final calls = fakeAdb(connected: true, run: (c) => null);
      expect(await HaleyShell.send('svc wifi disable'), (out: null, sent: true));
      expect(calls, ['connect', 'run'], reason: 'run once; not handed to a second shell');
      expect((await HaleyShell.startStoredSent({'label': 'x', 'package': 'a.b', 'action': 'a.b.GO'})).unknown, isTrue);
    });

    test('an answered command comes back as its output', () async {
      SharedPreferences.setMockInitialValues({});
      fakeAdb(connected: true, run: (c) => c.contains('am start') ? 'Starting: Intent { act=a.b.GO }' : 'hi');
      expect(await HaleyShell.send('echo hi'), (out: 'hi', sent: true));
      expect(await HaleyShell.startStoredSent({'label': 'x', 'package': 'a.b', 'action': 'a.b.GO'}), (started: true, unknown: false));
    });
  });
}
