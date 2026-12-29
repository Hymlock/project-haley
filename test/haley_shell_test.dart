import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_shell.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:private_agent/widgets/haley_shell_status.dart';
import 'package:shared_preferences/shared_preferences.dart';

const dump = '''
  Package: org.videolan.vlc  UID: 10321
      ShortcutInfo {id=playlist-3, flags=0x40b [Pin Man Ena], packageName=org.videolan.vlc, activity=null, shortLabel=Echoes of yesterday, resId=0[null], longLabel=null, intents=[Intent { act=vlc.mediashortcut:playlist:3 cmp=org.videolan.vlc/.StartActivity }], extras=null}
      ShortcutInfo {id=playlist-11, flags=0x40b [Pin Man Ena], packageName=org.videolan.vlc, activity=null, shortLabel=Eldritch inquiry, resId=0[null], longLabel=null, intents=[Intent { act=vlc.mediashortcut:playlist:11 cmp=org.videolan.vlc/.StartActivity }], extras=null}
      ShortcutInfo {id=old, flags=0x1 [Dyn], packageName=org.videolan.vlc, activity=null, shortLabel=Not pinned, resId=0[null], longLabel=null, intents=[Intent { act=x cmp=org.videolan.vlc/.StartActivity }], extras=null}
  Package: com.maps  UID: 10400
      ShortcutInfo {id=h, flags=0x40b [Pin Man Ena], packageName=com.maps, activity=null, shortLabel=Home, resId=0[null], longLabel=null, intents=[Intent { act=android.intent.action.VIEW dat=geo:0,0 (has extras) }], extras=null}
''';

void main() {
  testWidgets('the page still answers and Back still works while a reconnect takes its time', (tester) async {
    SharedPreferences.setMockInitialValues({'haley_skill_shell': true});
    final slow = Completer<Object?>();
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const adb = MethodChannel('haley/adb');
    bus.setMockMethodCallHandler(adb, (call) async => switch (call.method) {
          'status' => {'paired': true, 'wireless': true, 'wifi': true, 'connected': false, 'error': 'no_service'},
          'restart' => await slow.future,
          _ => false,
        });
    const shizuku = MethodChannel('shizuku_api');
    bus.setMockMethodCallHandler(shizuku, (call) async => false);
    addTearDown(() {
      bus.setMockMethodCallHandler(adb, null);
      bus.setMockMethodCallHandler(shizuku, null);
    });
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(
        onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: SingleChildScrollView(child: HaleyShellStatus())))),
        child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('haley-shell-restart')));
    await tester.pump();
    expect((await HaleyShell.status())['paired'], isTrue);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    slow.complete(true);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('a shell that failed to connect never reads as ready', () {
    const paired = {'paired': true, 'wireless': true, 'wifi': true, 'connected': false};
    expect(HaleyShell.why({...paired, 'error': ''}), contains('first needed'));
    expect(HaleyShell.why({...paired, 'error': 'no_service'}), contains('Tap Reconnect'));
  });

  test('pinned home-screen shortcuts are read from the phone, unpinned ones are not', () {
    final all = HaleyShell.parseShortcuts(dump);
    expect(all.map((s) => s.label), ['Echoes of yesterday', 'Eldritch inquiry', 'Home']);
    expect(all.first.component, 'org.videolan.vlc/org.videolan.vlc.StartActivity');
    expect(all.first.action, 'vlc.mediashortcut:playlist:3');
    expect(all.last.needsExtras, isTrue);
  });

  test('a shortcut is picked by its own name or the only one holding the words, never guessed', () {
    final all = HaleyShell.parseShortcuts(dump);
    expect(HaleyShell.pick(all, 'eldritch inquiry')?.action, 'vlc.mediashortcut:playlist:11');
    expect(HaleyShell.pick(all, 'Echoes')?.label, 'Echoes of yesterday');
    expect(HaleyShell.pick(all, 'e'), isNull);
    expect(HaleyShell.pick(all, 'blue train'), isNull);
    expect(HaleyShell.pick(all, 'home', package: 'org.videolan.vlc'), isNull);
  });

  test('the start command is built only from safe values; extras need a tap', () {
    final all = HaleyShell.parseShortcuts(dump);
    expect(HaleyShell.startCommand(all[1]),
        "am start -a 'vlc.mediashortcut:playlist:11' -n 'org.videolan.vlc/org.videolan.vlc.StartActivity'");
    expect(HaleyShell.startCommand(all.last), isNull);
    expect(
        HaleyShell.startCommand(
            const HaleyShortcut(label: 'x', package: 'p', action: "a'; rm -rf /", component: 'p/p.A')),
        isNull);
  });

  test('the pairing code is heard only in its own words', () {
    expect(HaleyShell.wantsCode('pairing code 123456'), isTrue);
    expect(HaleyShell.wantsCode('Pairing code is 123 456.'), isTrue);
    expect(HaleyShell.wantsCode('the code is 12345'), isFalse);
    expect(HaleyShell.wantsCode('call 123456'), isFalse);
  });

  test('a home-screen shortcut tapped while teaching is kept by its name and started by name', () async {
    const home = 'com.launcher', vlc = 'org.videolan.vlc';
    final s = HaleySkillLift.lift(
      'play Eldritch inquiry in VLC',
      [
        {'type': 'click', 'package': home, 'label': 'Eldritch inquiry', 'x': 100, 'y': 900},
      ],
      before: const SkillSnapshot(front: home),
      after: const SkillSnapshot(front: vlc, media: {'package': vlc, 'title': 'Track 1', 'playing': true}),
      launchers: {home},
      labels: {vlc: 'VLC'},
      byLabel: {'vlc': vlc},
      id: 's9',
    );
    expect(s.name, 'play {item} in VLC');
    expect(s.blanks, {'item': 'Eldritch inquiry'});
    expect(s.acts.single.params['shortcut'], '{item}');

    final asked = <String>[];
    String? front = home;
    Map<String, Object?>? media;
    final ports = SkillPorts(
      wait: Duration.zero,
      launch: (p) async => false,
      front: () async => front,
      media: () async => media,
      playFromSearch: (p, q) async => false,
      screenStep: (s) async => const StepSeen(false),
      pressKey: (k) async => false,
      setSetting: (n, v) async => false,
      readSetting: (n) async => null,
      shortcut: (label, package) async {
        asked.add(label);
        front = vlc;
        media = {'package': vlc, 'title': 'Other track', 'playing': true};
        return true;
      },
    );
    final out = await HaleySkillRunner(ports).run(s, {'item': 'Echoes of yesterday'});
    expect(asked, ['Echoes of yesterday']);
    expect(out.ok, isTrue);
  });

  test('a demonstration through a folder is kept as the shortcut own command, not as taps', () async {
    const home = 'com.launcher', vlc = 'org.videolan.vlc';
    final s = HaleySkillLift.lift(
      'VLC full list',
      [
        {'type': 'click', 'package': home, 'label': 'IF Forum itch.io ParchLock Haley', 'x': 100, 'y': 900},
        {'type': 'click', 'package': home, 'label': 'Eldritch inquiry', 'x': 300, 'y': 700},
      ],
      before: const SkillSnapshot(front: home),
      after: const SkillSnapshot(front: vlc, media: {'package': vlc, 'title': 'Track 1.mp3', 'playing': true}),
      launchers: {home},
      labels: {vlc: 'VLC'},
      byLabel: {'vlc': vlc},
      id: 's10',
    );
    HaleySkillPhone.command(s, ['IF Forum itch.io ParchLock Haley', 'Eldritch inquiry'], HaleyShell.parseShortcuts(dump));
    final p = s.acts.single.params;
    expect(s.acts.single.kind, 'play_media');
    expect(p['query'], 'Eldritch inquiry');
    expect((p['start'] as Map)['action'], 'vlc.mediashortcut:playlist:11');
    expect(s.acts.single.words, contains('direct command'));

    final started = <Object?>[];
    var taps = 0;
    String? front = home;
    Map<String, Object?>? media;
    final ports = SkillPorts(
      wait: Duration.zero,
      launch: (p) async => false,
      front: () async => front,
      media: () async => media,
      playFromSearch: (p, q) async => false,
      screenStep: (s) async { taps++; return const StepSeen(false); },
      pressKey: (k) async { taps++; return false; },
      setSetting: (n, v) async => false,
      readSetting: (n) async => null,
      start: (v) async {
        started.add(v['action']);
        front = vlc;
        media = {'package': vlc, 'title': 'Whatever.mp3', 'playing': true};
        return true;
      },
    );
    final out = await HaleySkillRunner(ports).run(s, const {});
    expect(started, ['vlc.mediashortcut:playlist:11']);
    expect(taps, 0);
    expect(out.ok, isTrue);
  });

  test('every queue row can be cancelled or stopped by itself', () async {
    final runs = HaleyRuns.instance;
    final run = runs.begin('three', ['one', 'two', 'three'], expected: const Duration(minutes: 1));
    var stopped = 0;
    run.steps[0].state = RunState.running;
    run.steps[0].onStop = () async => stopped++;
    run.steps[0].done = 3;
    run.steps[0].total = 8;
    expect(run.steps[0].status, contains('3 of 8'));
    run.steps[1].line = 1;
    expect(run.steps[1].status, contains('next in line'));
    expect(run.stopStep(2), isTrue);
    expect(run.steps[1].state, RunState.cancelled);
    expect(run.steps[2].state, RunState.queued, reason: 'the rest stay in line');
    expect(run.stopStep(1), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(stopped, 1);
    run.cancelRest();
  });

  test('every way the owner said it reaches the shortcut by name (phone log, Dec 9 22:42)', () {
    expect(HaleySkillPhone.shortcutAsk("Play hemlock grove's shortcut"), (heard: "hemlock grove's", named: true));
    expect(HaleySkillPhone.shortcutAsk('Start hemlock grows shortcut'), (heard: 'hemlock grows', named: true));
    expect(HaleySkillPhone.shortcutAsk('Dark hemlock growth short cut'), (heard: 'hemlock growth', named: true));
    expect(HaleySkillPhone.shortcutAsk('start my Hemlock Grove shortcut'), (heard: 'Hemlock Grove', named: true));
    expect(HaleySkillPhone.shortcutAsk('what is a shortcut'), isNull);
    // Close enough to be offered ("Did you mean Hymlock Groves?"), the clearest one started.
    for (final h in ["hemlock grove's", 'hemlock grows', 'hemlock growth', 'Hemlock Grove']) {
      expect(HaleyNameMatch.score(h, 'Hymlock Groves'), greaterThanOrEqualTo(HaleyNameMatch.closeScore), reason: h);
    }
  });

  test('any common verb reaches the same name lookup', () {
    for (final v in ['open', 'start', 'play', 'launch', 'run', 'go to', 'show me', 'take me to', 'put on', 'pull up', 'fire up']) {
      expect(HaleySkillPhone.shortcutAsk('$v hymlock groves')?.heard, 'hymlock groves', reason: v);
      expect(HaleySkillPhone.shortcutAsk('$v my hymlock groves shortcut')?.named, isTrue, reason: v);
    }
  });

  test('pairing asks for notifications first: the code goes into one', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const adb = MethodChannel('haley/adb');
    final calls = <String>[];
    messenger.setMockMethodCallHandler(adb, (c) async {
      calls.add(c.method);
      return c.method == 'openDeveloperOptions' ? true : null;
    });
    final before = HaleyShell.notesAllowed;
    addTearDown(() {
      HaleyShell.notesAllowed = before;
      messenger.setMockMethodCallHandler(adb, null);
    });
    HaleyShell.notesAllowed = () async => false;
    expect(await HaleyShell.pairStart(openSettings: false), isFalse);
    expect(calls, isEmpty);
    HaleyShell.notesAllowed = () async => true;
    expect(await HaleyShell.pairStart(), isTrue);
    expect(calls, ['pairStart', 'openDeveloperOptions']);
  });

  test('a shortcut for an app that is not running is sent again only if nothing came up', () {
    const c = "am start -a 'vlc.mediashortcut:playlist:14' -n 'org.videolan.vlc/.StartActivity'";
    final w = HaleyShell.coldSafe(c, 'org.videolan.vlc');
    expect(w, startsWith("pidof 'org.videolan.vlc' >/dev/null || cold=1; $c;"));
    expect(RegExp(RegExp.escape(c)).allMatches(w).length, 2, reason: 'once, and once more only when cold');
    expect(w, contains("grep -q 'org.videolan.vlc/'"));
    expect(w, contains('state:started'));
    expect(HaleyShell.coldSafe(c, "bad'pkg"), c);
  });
}
