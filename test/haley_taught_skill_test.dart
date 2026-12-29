import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A pretend phone: records what the runner did and answers as told.
class Phone {
  String? front;
  Map<String, Object?>? media;
  final settings = <String, Object?>{};
  final did = <String>[];
  bool direct = true, screen = true;
  String? Function(String command)? shell;

  SkillPorts ports() => SkillPorts(
        wait: Duration.zero,
        launch: (p) async {
          did.add('launch $p');
          if (direct) front = p;
          return direct;
        },
        front: () async => front,
        media: () async => media,
        playFromSearch: (p, q) async {
          did.add('play $p "$q"');
          if (direct) media = {'package': p, 'title': q, 'playing': true};
          return direct;
        },
        screenStep: (s) async {
          did.add('screen ${s['action']} ${s['text'] ?? ''}'.trim());
          return StepSeen(screen);
        },
        pressKey: (k) async {
          did.add('key $k');
          return screen;
        },
        setSetting: (n, v) async {
          did.add('set $n $v');
          if (direct) settings[n] = v;
          return direct;
        },
        readSetting: (n) async => settings[n],
        shell: shell == null
            ? null
            : (c) async {
                did.add('shell $c');
                return shell!(c);
              },
      );
}

const home = 'com.launcher';
const vlc = 'org.videolan.vlc';

TaughtSkill playAlbum() => HaleySkillLift.lift(
      'play Blue Train in VLC',
      [
        {'type': 'click', 'package': home, 'label': 'VLC', 'x': 100, 'y': 900},
        {'type': 'click', 'package': vlc, 'label': 'Albums', 'x': 200, 'y': 300},
        {'type': 'scroll', 'package': vlc, 'direction': 'down'},
        {'type': 'click', 'package': vlc, 'label': 'Blue Train', 'x': 200, 'y': 600},
      ],
      before: const SkillSnapshot(front: home),
      after: const SkillSnapshot(front: vlc, media: {'package': vlc, 'title': 'Moment’s Notice', 'album': 'Blue Train', 'playing': true}),
      launchers: {home},
      labels: {vlc: 'VLC'},
      byLabel: {'vlc': vlc},
      id: 's1',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyTaughtSkills.instance.resetForTest();
  });

  test('an app whose screen is pressed next opens on its first page, even when it is already in front', () async {
    final opened = <String>[], pressed = <String>[];
    SkillPorts ports() => SkillPorts(
          wait: Duration.zero,
          launch: (p) async { opened.add('as left $p'); return true; },
          launchFresh: (p) async { opened.add('first page $p'); return true; },
          front: () async => 'com.settings', media: () async => null, playFromSearch: (p, q) async => false,
          screenStep: (s) async { pressed.add('${s['text']}'); return const StepSeen(true); },
          pressKey: (k) async => true, setSetting: (n, v) async => false, readSetting: (n) async => null,
        );
    final open = SkillAct('open_app', {'package': 'com.settings', 'label': 'Settings'});
    final shown = TaughtSkill(id: '1', name: 'display', acts: [open,
      SkillAct('screen', {'package': 'com.settings', 'steps': [{'action': 'click_text', 'text': 'Display'}]})]);
    expect((await HaleySkillRunner(ports()).run(shown, const {})).ok, isTrue);
    expect(opened, ['first page com.settings']);
    expect(pressed, ['Display']);
    // Only opened: it is there already, and stays on the page it is on.
    opened.clear();
    expect((await HaleySkillRunner(ports()).run(TaughtSkill(id: '2', name: 'settings', acts: [open]), const {})).ok, isTrue);
    expect(opened, isEmpty);
  });

  test('a demonstration is kept as what it achieved, not as its taps', () {
    final s = playAlbum();
    expect(s.name, 'play {item} in VLC');
    expect(s.blanks, {'item': 'Blue Train'});
    expect(s.acts.map((a) => a.kind), ['play_media']);
    expect(s.acts.single.params['package'], vlc);
    expect(s.acts.single.params['query'], '{item}');
    expect(s.acts.single.ways.first, SkillWay.direct);
    expect((s.acts.single.params['steps'] as List).length, 3, reason: 'the taps stay as the last way');
    expect(s.acts.single.words, 'Play {item} in VLC');
  });

  test('the home screen is context, typed text becomes a blank, a private field is never kept', () {
    final s = HaleySkillLift.lift(
      'search maps for coffee',
      [
        {'type': 'click', 'package': home, 'label': 'Maps', 'x': 1, 'y': 1},
        {'type': 'click', 'package': 'com.maps', 'label': 'Search here', 'x': 1, 'y': 1},
        {'type': 'type', 'package': 'com.maps', 'text': 'coffee'},
        {'type': 'secret', 'package': 'com.maps'},
      ],
      launchers: {home},
      byLabel: {'maps': 'com.maps'},
    );
    expect(s.name, 'search maps for {words}');
    expect(s.acts.map((a) => a.kind), ['open_app', 'screen', 'pause_for_owner']);
    expect(s.acts.first.params['package'], 'com.maps');
    expect((s.acts[1].params['steps'] as List).last, {'action': 'type_text', 'text': '{words}'});
    expect(s.toJson().toString(), isNot(contains('secret')));
  });

  test('a setting that changed is an act; one that only drifted is not', () {
    final s = HaleySkillLift.lift('movie mode', const [],
        before: const SkillSnapshot(settings: {'brightness': 0.8, 'volume': 0.50}),
        after: const SkillSnapshot(settings: {'brightness': 0.2, 'volume': 0.52}));
    expect(s.acts.map((a) => a.words), ['Set brightness to 0.2']);
  });

  test('asking by name fills the blanks; speech punctuation and "run macro" do not matter', () async {
    final store = HaleyTaughtSkills.instance;
    await store.keep(playAlbum());
    expect(store.match('Play Kind of Blue in VLC.')!.blanks, {'item': 'kind of blue'});
    expect(store.match('run macro play blue train in vlc')!.skill.id, 's1');
    expect(store.match('play something'), isNull);
    await store.addSaying('s1', 'put on {item}');
    expect(store.match('put on giant steps')!.blanks, {'item': 'giant steps'});
    expect(await store.rename('s1', 'vlc time'), isFalse, reason: 'a name that lost its blank could not fill it');
    expect(await store.rename('s1', 'vlc play {item}'), isTrue);
    expect(HaleyTaughtSkills.named('run macro nothing like it'), isTrue);

    store.resetForTest();
    SharedPreferences.setMockInitialValues({
      'haley_taught_skills_v1': (await SharedPreferences.getInstance()).getString('haley_taught_skills_v1')!,
    });
    await store.load(again: true);
    expect(store.skills.single.name, 'vlc play {item}');
    expect(store.skills.single.acts.single.params['shown'], 'Blue Train');
  });

  test('a skill is found by its name however it is asked for', () async {
    final store = HaleyTaughtSkills.instance;
    store.resetForTest();
    await store.keep(TaughtSkill(id: 'v', name: 'VLC Full List', acts: [SkillAct('open_app', {'package': 'org.videolan.vlc', 'label': 'VLC'})]));
    for (final said in ['Play VLC full list', 'Play the VLC full list.', 'open my vlc full list please', 'VLC full list', 'Haley, start the VLC full list skill', 'can you put on the VLC full list for me']) {
      expect(store.match(said)?.skill.id, 'v', reason: said);
    }
    expect(store.match('play vlc'), isNull);
    expect(store.match('play the full list on youtube'), isNull);
  });

  test('the strongest way that works is used and checked; taps are never replayed for another item', () async {
    final phone = Phone();
    final run = HaleySkillRunner(phone.ports());
    final s = playAlbum();
    final ok = await run.run(s, {'item': 'Kind of Blue'});
    expect(ok.ok, isTrue);
    expect(phone.did, ['play $vlc "Kind of Blue"']);
    expect(ok.spoken, 'Done: play Kind of Blue in VLC.');

    // No direct way and no shell: the recorded taps would play Blue Train, so nothing is tapped.
    final stuck = Phone()..direct = false;
    final no = await HaleySkillRunner(stuck.ports()).run(playAlbum(), {'item': 'Kind of Blue'});
    expect(no.ok, isFalse);
    expect(stuck.did.where((d) => d.startsWith('screen')), isEmpty);
    expect(no.spoken, contains('Nothing else was tried'));

    // The same item as shown: the taps are a fair last way, but the player must really start.
    final taps = Phone()..direct = false;
    final tapped = await HaleySkillRunner(taps.ports()).run(playAlbum(), {'item': 'Blue Train'});
    expect(taps.did.where((d) => d.startsWith('screen')).length, 3);
    expect(tapped.ok, isFalse, reason: 'tapping went through but nothing is playing');
  });

  test('the shell route is used only when the owner turned it on, and only fixed commands', () async {
    final off = Phone()..direct = false;
    final s = TaughtSkill(id: 'a', name: 'open maps', acts: [SkillAct('open_app', {'package': 'com.maps', 'label': 'com.maps'})]);
    expect((await HaleySkillRunner(off.ports()).run(s, const {})).ok, isFalse);
    expect(off.did.where((d) => d.startsWith('shell')), isEmpty);

    final on = Phone()..direct = false;
    on.shell = (c) {
      on.front = 'com.maps';
      return 'Events injected: 1';
    };
    final r = await HaleySkillRunner(on.ports()).run(s, const {});
    expect(r.ok, isTrue);
    expect(on.did.last, 'shell monkey -p com.maps -c android.intent.category.LAUNCHER 1');
    // The way that worked is remembered for the Skills page, but the order is not changed:
    // the strongest way is first again on the next run (it used to stick to what worked last).
    expect(s.acts.single.lastWay, SkillWay.shell);
    expect(s.acts.single.tryOrder(DateTime.now()).first, SkillWay.direct);

    expect(SkillShell.openApp('com.maps; rm -rf /'), isNull);
    expect(SkillShell.playFromSearch(vlc, "x'; reboot"), isNull);
    expect(SkillShell.playFromSearch(vlc, 'kind of blue'), contains("--es query 'kind of blue'"));
    expect(SkillShell.setting('airplane', true), isNull);
  });

  test('a step that did not have its result stops the skill honestly; a private field hands over', () async {
    final phone = Phone();
    final s = TaughtSkill(id: 'b', name: 'two things', acts: [
      SkillAct('setting', {'name': 'brightness', 'value': 0.2}),
      SkillAct('open_app', {'package': 'com.maps', 'label': 'Maps'}),
      SkillAct('pause_for_owner', {'package': 'com.maps'}),
      SkillAct('screen', {'package': 'com.maps', 'steps': [{'action': 'click_text', 'text': 'Pay'}]}),
    ]);
    final r = await HaleySkillRunner(phone.ports()).run(s, const {});
    expect(r.ok, isFalse);
    expect(r.spoken, contains('private field'));
    expect(phone.did, ['set brightness 0.2', 'launch com.maps']);

    final wrong = Phone();
    final ports = wrong.ports();
    final lying = SkillPorts(
        wait: Duration.zero, launch: (p) async => true, front: () async => 'com.other', media: ports.media,
        playFromSearch: ports.playFromSearch, screenStep: (s) async => const StepSeen(false), pressKey: (k) async => false,
        setSetting: ports.setSetting, readSetting: ports.readSetting);
    final open = TaughtSkill(id: 'c', name: 'open maps', acts: [SkillAct('open_app', {'package': 'com.maps', 'label': 'Maps'})]);
    final bad = await HaleySkillRunner(lying).run(open, const {});
    expect(bad.ok, isFalse, reason: 'another app in front is not this skill done');

    var stop = false;
    final cancelled = await HaleySkillRunner(Phone().ports()).run(s, const {}, cancelled: () => stop = true);
    expect(cancelled.spoken, startsWith('Stopped.'));
    expect(stop, isTrue);
  });

  test('presses are told, and one that changed nothing stops the skill', () async {
    final s = TaughtSkill(id: 'p', name: 'battery look', acts: [
      SkillAct('screen', {'steps': [for (final t in ['Battery 100%', 'Usage', 'More']) {'action': 'click_text', 'text': t}]}),
    ]);
    final base = Phone().ports();
    SkillPorts ports(Future<StepSeen> Function(Map<String, Object?>) step) => SkillPorts(
        launch: base.launch, front: base.front, media: base.media, playFromSearch: base.playFromSearch, pressKey: base.pressKey,
        setSetting: base.setSetting, readSetting: base.readSetting, wait: Duration.zero, screenStep: step);
    final ok = await HaleySkillRunner(ports((s) async => StepSeen(true, label: '${s['text']}'.split(' ').first, changed: true))).run(s, const {});
    expect(ok.spoken, 'Done: battery look. I pressed Battery, pressed Usage, then pressed More.');

    final pressed = <Object?>[];
    final still = await HaleySkillRunner(ports((s) async {
      pressed.add(s['text']);
      return StepSeen(true, changed: s['text'] != 'Usage');
    })).run(s, const {});
    expect(still.ok, isFalse);
    expect(still.unknown, isTrue, reason: 'it may still land: never sent again');
    expect(still.spoken, 'I pressed Battery 100%. I pressed Usage, but nothing changed on the screen, so I stopped there.');
    expect(pressed, ['Battery 100%', 'Usage']);

    final kept = await HaleySkillRunner(ports((s) async => const StepSeen(false, why: 'Android wants your own tap on this one.'))).run(s, const {});
    expect(kept.spoken, contains('Android wants your own tap on this one. Nothing else was tried.'));
  });

  test('same taught name or alias never chooses the first saved skill', () async {
    final store = HaleyTaughtSkills.instance;
    final morning = TaughtSkill(id: 'one', name: 'Morning List', acts: []);
    final evening = TaughtSkill(id: 'two', name: 'Night List', acts: []);
    await store.keep(morning);
    await store.keep(evening);
    await store.addSaying('two', 'Morning List');
    expect(store.match('run macro morning list'), isNull);
    expect(store.matching('run macro morning list').map((h) => h.skill.id), unorderedEquals(['one', 'two']));
    expect(store.match('run macro night list')?.skill.id, 'two');
    expect(await store.rename('two', 'Morning List'), isFalse);
    expect(await HaleySkillPhone.answer('run macro morning list'), contains('Nothing ran'));
    expect(await HaleySkillPhone.answer('run macro nowhere'), contains('do not have a skill'));
    await store.addSaying('one', 'go to morning list');
    expect(store.matching('go to morning list').length, 2,
        reason: 'the same skill is not counted again from its second saying');
  });

  test('non-Latin names remain distinct and broken stored templates are ignored', () async {
    final store = HaleyTaughtSkills.instance;
    await store.keep(TaughtSkill(id: 'roman', name: 'Morning', acts: []));
    await store.keep(TaughtSkill(id: 'jp', name: 'Morning 日本語', acts: []));
    expect(store.match('run macro morning 日本語')?.skill.id, 'jp');
    expect(store.match('run macro morning')?.skill.id, 'roman');
    await store.addSaying('jp', '{bad} and {bad}');
    expect(store.match('run macro apples and oranges'), isNull);
  });
}