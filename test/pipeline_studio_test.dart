import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_legacy.dart';
import 'package:private_agent/pipeline_studio/studio_nodes.dart';
import 'package:private_agent/pipeline_studio/studio_png.dart';
import 'package:private_agent/pipeline_studio/studio_services.dart';
import 'package:private_agent/pipeline_studio/studio_templates.dart';
import 'package:private_agent/pipeline_studio/studio_triggers.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/screens/pipeline_studio/pipeline_studio_screen.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeServices implements StudioServices {
  final spoken = <String>[];
  late Uint8List png;
  Completer<void>? hold;
  @override
  Future<String> chat(String prompt) async => 'CHAT(${prompt.split('\n').first})';
  @override
  Future<String> translate(String text, String language, {String from = 'english'}) async => '[$from>$language] $text';
  @override
  Future<String> describeImage(StudioImage image, String question) async => 'DESC($question)';
  final seeds = <int?>[];
  @override
  Future<StudioImage> generateImage(String prompt, {int? seed}) async {
    await hold?.future;
    seeds.add(seed);
    return StudioImage(png, prompt, seed: seed);
  }
  @override
  Future<StudioImage> cameraPicture() async => StudioImage(png, 'camera');
  @override
  Future<String> searchNotes(String query) async => 'note about $query';
  int saved = 0;
  @override
  Future<int> savePictures(List<StudioImage> images) async {
    savedPictures.addAll(images);
    return saved += images.length;
  }
  final files = <String>[];
  @override
  Future<String> saveToFolder(String name, String format, Uint8List bytes) async {
    files.add('$name.$format');
    return 'Saved $name.$format';
  }
  @override
  Future<String> listen(int seconds) async => 'heard words';
  @override
  Future<String> pickDocumentText({bool camera = false}) async => camera ? 'scanned' : 'picked';
  final jarvis = <String>[];
  @override
  Future<void> askJarvis(String command) async => jarvis.add(command);
  final savedPictures = <StudioImage>[];
  @override
  Future<List<StudioImage>> pickPictures(int max) async => [StudioImage(png, 'picked')];
  @override
  Future<String> runScript(String script, String input) async => 'JS($input)';
  @override
  Future<String> recallMemory(String subject) async => 'MEM($subject)';
  final apps = <String>[];
  @override
  Future<String> openApp(String name) async {
    apps.add(name);
    return name;
  }
  @override
  Future<StudioAudio> generateAudio(String prompt, int seconds, {String? lyrics, bool allowOnline = false, bool Function()? cancelled}) async => StudioAudio('a1', 'v', prompt);
  @override
  Future<void> playAudio(StudioAudio audio) async {}
  @override
  Future<void> speak(String text) async => spoken.add(text);
  @override
  Future<List<StudioImage>> recentImages(int count) async => [StudioImage(png, 'old')];
  @override
  Future<String> readDocument(String name) async => 'doc $name';
  @override
  Future<String> clipboardText() async => 'clip';
  @override
  Future<void> copyText(String text) async {}
  @override
  Future<void> saveNote(String title, String body) async {}
}

Future<Uint8List> tinyPng() async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 4, 2), Paint()..color = const Color(0xFFFF0000));
  final img = await rec.endRecording().toImage(4, 2);
  return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  late FakeServices fake;
  late StudioSession s;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    fake = FakeServices();
    s = StudioSession(services: fake);
    await s.load();
  });

  test('concurrent Studio callers await the same restore and can retry a failed read', () async {
    final gate = Completer<SharedPreferences>();
    int reads = 0;
    final session = StudioSession(services: fake, prefs: () {
      reads++;
      return reads == 1 ? gate.future : SharedPreferences.getInstance();
    });
    final first = session.load();
    final second = session.load();
    expect(identical(first, second), isTrue);
    final failures = Future.wait([expectLater(first, throwsStateError), expectLater(second, throwsStateError)]);
    gate.completeError(StateError('synthetic storage failure'));
    await failures;
    await session.load();
    expect(reads, 2);
    expect(session.ordered, isNotEmpty);
  });

  test('a missing presenter cannot say Studio opened', () async {
    expect(await StudioVoice(s).handle('open Pipeline Studio'), contains('could not open'));
    s.putSaved('Daily', s.encode());
    expect(s.findSaved(''), isNull);
    s.putSaved('daily', s.encode());
    expect(s.findSaved('DAILY'), isNull);
  });

  test('Home runs an exact saved local text graph but never scripts or tools', () async {
    s.newWorkflow();
    final start = s.addNode('trigger.manual')!;
    final upper = s.addNode('text.upper')!;
    final show = s.addNode('out.show')!;
    s.connect(start, upper);
    s.connect(upper, show);
    s.putSaved('Clean text', s.encode());
    expect(await s.runSavedHomeText('clean text', 'sample words'), 'SAMPLE WORDS');
    expect(await s.runSavedHomeText('clean', 'sample words'), contains('exact name'));
    final before = s.history.length;
    s.addNode('in.camera');
    s.putSaved('Needs camera', s.encode());
    expect(await s.runSavedHomeText('Needs camera', ''), contains('I did not start it'));
    expect(s.history.length, before);
    expect(await s.runSavedHomeText('Clean text', List.filled(601, 'x').join()), contains('too long'));
  });

  test('wake-card workflow refuses saved file writes and requests to Haley before any node runs', () async {
    for (final (type, fields) in <(String, Map<String, Object?>)>[
      ('out.file', {'name': 'Sample', 'format': 'txt'}),
      ('tool.jarvis', {'command': 'What time is it?'}),
    ]) {
      s.newWorkflow();
      final start = s.addNode('trigger.manual')!;
      final show = s.addNode('out.show')!;
      s.connect(start, show);
      expect(s.addNode(type, data: fields), isNotNull);
      s.putSaved(type, s.encode());
      final before = s.history.length;

      expect(await s.runSavedHomeText(type, 'Sample'), contains('I did not start it'));
      expect(s.history.length, before);
      expect(s.queue, isEmpty);
      expect(fake.files, isEmpty);
      expect(fake.jarvis, isEmpty);
    }
  });

  test('opening another workflow supersedes a pending history read', () async {
    s.newWorkflow(starter: true);
    s.history.add(StudioHistoryEntry('Earlier', DateTime(2026), 'Done',
        [const StudioResult('old', 'Old', 'stale answer')], s.encode()));
    final opening = s.openHistory(0);
    s.newWorkflow();
    final currentStatus = s.status;
    await opening;
    expect(s.results, isEmpty);
    expect(s.status, currentStatus);
    expect(s.name, 'New workflow');
  });

  test('clearing reviewed history preserves a later run after reload', () async {
    final old = StudioHistoryEntry('Reviewed', DateTime(2026), 'Done', [], '{}');
    final newer = StudioHistoryEntry('Arrived later', DateTime(2026, 1, 2), 'Done', [], '{}');
    s.history.add(old);
    final reviewed = s.history.toList();
    s.history.insert(0, newer);
    await s.clearHistory(reviewed);
    expect(s.history.map((e) => e.name), ['Arrived later']);
    final reopened = StudioSession(services: fake);
    await reopened.load();
    expect(reopened.history.map((e) => e.name), ['Arrived later']);
  });

  test('automatic starts stay off until turned on, then match their own steps', () async {
    SharedPreferences.setMockInitialValues({});
    final s = StudioSession(services: FakeServices());
    await s.load();
    Future<void> saved(String name, String type, Map<String, Object?> fields) async {
      s.newWorkflow();
      expect(s.addNode(type, data: fields), isNotNull);
      await s.save(name);
    }
    await saved('Invoice watcher', 'trigger.notification', {'app': 'whatsapp', 'words': 'invoice'});
    await saved('Morning', 'trigger.schedule', {'time': '7:30', 'days': 'weekdays'});
    await saved('Desk tag', 'trigger.nfc', {'tag': ''});
    expect(s.savedTriggers().map((t) => t.workflow).toSet(), {'Invoice watcher', 'Morning', 'Desk tag'});
    final started = <String>[];
    var now = DateTime(2026, 12, 7, 7, 30); // a Monday
    final t = StudioTriggers(
      session: s,
      clock: () => now,
      start: (w, input) async => started.add('$w|$input'),
      events: const Stream.empty(),
    );
    await t.load();
    expect(await t.notification('com.whatsapp', 'Ann', 'Here is the invoice'), isEmpty, reason: 'off by default');
    expect(await t.tick(), isEmpty);
    await t.setOn(StudioTriggerKind.notification, true);
    await t.setOn(StudioTriggerKind.schedule, true);
    await t.setOn(StudioTriggerKind.nfc, true);
    expect(await t.notification('com.whatsapp', 'Ann', 'Hello'), isEmpty);
    expect(await t.notification('com.whatsapp', 'Ann', 'Here is the invoice'), ['Invoice watcher']);
    expect(await t.notification('com.whatsapp', 'Ann', 'Another invoice'), isEmpty, reason: 'once a minute');
    expect(await t.tick(), ['Morning']);
    expect(await t.tick(), isEmpty, reason: 'once per minute');
    now = DateTime(2026, 12, 12, 7, 30); // Saturday
    expect(await t.tick(), isEmpty);
    expect(await t.onEvent({'kind': 'nfc', 'tag': '04a1'}), ['Desk tag']);
    expect(await t.unlocked(), isEmpty, reason: 'no unlock step and unlock is off');
    // A wake turn on the card over another app arrives as an event with its words.
    await saved('Lights', 'trigger.wake', {'phrase': 'lights'});
    expect(await t.onEvent({'kind': 'wake', 'words': 'lights on please'}), isEmpty, reason: 'off until the owner turns it on');
    await t.setOn(StudioTriggerKind.wake, true);
    expect(await t.onEvent({'kind': 'wake', 'words': 'what time is it'}), isEmpty, reason: 'not its words');
    expect(await t.onEvent({'kind': 'wake', 'words': 'Lights on please'}), ['Lights']);
    expect(await t.onEvent({'kind': 'wake', 'words': 'lights off'}), isEmpty, reason: 'once a minute, so never twice for one wake');
    expect(started.last, 'Lights|Lights on please');
    expect(started.first, 'Invoice watcher|com.whatsapp: Ann: Here is the invoice');
    expect(StudioTriggers.normalTime('8.5'), '08:05');
    expect(StudioTriggers.normalTime('25:00'), isNull);
  });

  test('a routine that does something waits for the unlock, and is dropped when it no longer stands', () async {
    SharedPreferences.setMockInitialValues({});
    final s = StudioSession(services: FakeServices());
    await s.load();
    s.newWorkflow();
    s.addNode('trigger.charging', data: {'when': 'plugged in'});
    s.addNode('tool.app', data: {'name': 'Maps'});
    await s.save('Car');
    s.newWorkflow();
    s.addNode('trigger.charging', data: {'when': 'plugged in'});
    s.addNode('out.show');
    await s.save('Words');
    expect(s.savedHarmless('Car'), isFalse);
    expect(s.savedHarmless('Words'), isTrue);
    var unlocked = false, now = DateTime(2026, 12, 11, 18);
    final started = <String>[];
    final t = StudioTriggers(session: s, clock: () => now, events: const Stream.empty(), ask: (_) async => true,
        unlocked: () async => unlocked, start: (w, input) async => started.add(w));
    await t.setOn(StudioTriggerKind.charging, true);
    Future<void> plug() async {
      now = now.add(const Duration(hours: 1));
      await t.onEvent({'kind': 'charging', 'when': 'plugged in'});
      await pumpEventQueue();
    }
    await plug();
    expect(started, ['Words'], reason: 'nothing that does something runs while locked');
    await t.release();
    expect(started, ['Words']);
    unlocked = true;
    await t.release();
    await pumpEventQueue();
    expect(started, ['Words', 'Car']);
    // Too old, switched off, or changed since: dropped.
    for (final spoil in <Future<void> Function()>[
      () async => now = now.add(const Duration(minutes: 16)),
      () async => t.setOn(StudioTriggerKind.charging, false),
      () async => s.addStepToSaved('Car', 'out.show', const {}),
    ]) {
      unlocked = false;
      await t.setOn(StudioTriggerKind.charging, true);
      await plug();
      started.clear();
      await spoil();
      unlocked = true;
      await t.release();
      await pumpEventQueue();
      expect(started, isEmpty);
    }
    // Locked again before the step itself: the step does not run.
    unlocked = false;
    final run = await s.runSavedQuietly('Car', '', mayAct: () async => unlocked);
    expect('${run?.error}', contains('locked'));
  });

  test('routines start by what is happening around the phone', () async {
    SharedPreferences.setMockInitialValues({});
    final s = StudioSession(services: FakeServices());
    await s.load();
    s.newWorkflow(starter: true);
    await s.save('Lights');
    s.newWorkflow(starter: true);
    await s.save('Drive');
    final started = <String>[];
    final refused = <StudioTriggerKind>{};
    var now = DateTime(2026, 12, 11, 18);
    final t = StudioTriggers(
      session: s,
      clock: () => now,
      start: (w, input) async => started.add('$w|$input'),
      events: const Stream.empty(),
      ask: (k) async => !refused.contains(k),
      places: () async => [{'name': 'home', 'lat': 38.2, 'lon': -80.1}],
    );
    final voice = StudioVoice(s, t);
    expect(await t.onEvent({'kind': 'place', 'when': 'arrive', 'name': 'home'}), isEmpty);
    expect(await voice.handle('Run my Lights workflow when I get home.'), contains('when you arrive at home'));
    expect(t.isOn(StudioTriggerKind.place), isTrue);
    expect(await t.onEvent({'kind': 'place', 'when': 'leave', 'name': 'home'}), isEmpty);
    expect(await t.onEvent({'kind': 'place', 'when': 'arrive', 'name': 'work'}), isEmpty);
    expect(await t.onEvent({'kind': 'place', 'when': 'arrive', 'name': 'home'}), ['Lights']);
    expect(started, ['Lights|You arrived at home.']);
    expect(await t.onEvent({'kind': 'place', 'when': 'arrive', 'name': 'home'}), isEmpty, reason: 'a place is not entered twice in five minutes');
    expect(await voice.handle('when I get to the gym, start the Lights workflow'), contains('do not know where gym is'));
    expect(await voice.handle('when my Subaru connects run the workflow Drive'), contains('when subaru connects'));
    now = now.add(const Duration(hours: 1));
    expect(await t.onEvent({'kind': 'bluetooth', 'when': 'connects', 'name': 'SUBARU BT'}), ['Drive']);
    refused.add(StudioTriggerKind.walking);
    expect(await voice.handle('run the Drive workflow when I start walking'), contains('did not give me the permission'));
    expect(t.isOn(StudioTriggerKind.walking), isFalse);
    expect(s.savedTriggers().length, 2);
    expect(await voice.handle('run the Lights workflow when I get home'), contains('when you arrive at home'));
    expect(s.savedTriggers().length, 2, reason: 'asked twice, added once');
    expect(await voice.handle('stop running my Lights workflow automatically'), 'Lights no longer starts by itself.');
    expect(s.savedTriggers().map((e) => e.workflow), ['Drive']);
  });

  test('spoken starts, however they are put', () {
    const asks = <String, (StudioTriggerKind, String)>{
      'when I plug in my phone': (StudioTriggerKind.charging, 'plugged in'),
      'when the phone starts charging': (StudioTriggerKind.charging, 'plugged in'),
      'whenever I put it on the charger': (StudioTriggerKind.charging, 'plugged in'),
      'when I unplug the phone': (StudioTriggerKind.charging, 'unplugged'),
      'when I take my phone off the charger': (StudioTriggerKind.charging, 'unplugged'),
      'when I put my phone in my pocket': (StudioTriggerKind.pocket, 'goes in'),
      'when my phone is in my pocket': (StudioTriggerKind.pocket, 'goes in'),
      'when I take the phone out of my pocket': (StudioTriggerKind.pocket, 'comes out'),
      'when it gets dark': (StudioTriggerKind.dark, 'gets dark'),
      'when I turn off the lights': (StudioTriggerKind.dark, 'gets dark'),
      "when it's bright outside": (StudioTriggerKind.dark, 'gets light'),
      'when I start walking': (StudioTriggerKind.walking, 'starts walking'),
      'when I go for a run': (StudioTriggerKind.walking, 'starts running'),
      'as soon as I stop walking': (StudioTriggerKind.walking, 'stops'),
      'when I get home': (StudioTriggerKind.place, 'arrive'),
      'every time I arrive at work': (StudioTriggerKind.place, 'arrive'),
      'when I leave the office': (StudioTriggerKind.place, 'leave'),
      'when my headphones disconnect': (StudioTriggerKind.bluetooth, 'disconnects'),
      'when my phone connects to the car': (StudioTriggerKind.bluetooth, 'connects'),
    };
    asks.forEach((w, want) {
      final got = StudioTriggers.fromWords(w);
      expect((got?.kind, got?.fields['when']), want, reason: w);
    });
    expect(StudioTriggers.fromWords('when I get home')!.fields['place'], 'home');
    expect(StudioTriggers.fromWords('when I leave the office')!.fields['place'], 'office');
    expect(StudioTriggers.fromWords('when my phone connects to the car')!.fields['device'], 'car');
    expect(StudioTriggers.fromWords('when I unlock my phone')!.kind, StudioTriggerKind.unlock);
    expect(StudioTriggers.fromWords('at 7:30 am on weekdays')!.fields, {'time': '07:30', 'days': 'weekdays'});
    expect(StudioTriggers.fromWords('every night at 10')!.fields['time'], '22:00');
    expect(StudioTriggers.fromWords('at 6 pm every day')!.fields, {'time': '18:00', 'days': 'every day'});
    for (final w in ['on a red car', 'when pigs fly', 'at the beach', 'with my notes']) {
      expect(StudioTriggers.fromWords(w), isNull, reason: w);
    }
  });

  test('planner, memory and app steps exist and clean the plan', () {
    for (final t in ['ai.plan', 'tool.memory', 'tool.app']) {
      expect(studioSpecs[t], isNotNull, reason: t);
      expect(HaleySkillBook.all.any((s) => s.id == 'studio.node.$t'), isTrue, reason: t);
    }
    expect(studioPlanSteps('1. Buy milk\n- Call Sam\n\nStep 3: Pay rent\n4) Rest', 3), ['Buy milk', 'Call Sam', 'Pay rent']);
  });

  test('a step working through a list reports item progress', () async {
    s.newWorkflow();
    final list = s.addNode('in.list', data: {'items': 'one\ntwo\nthree'})!;
    final chat = s.addNode('ai.chat', data: {'instruction': 'Shorten.'})!;
    final show = s.addNode('out.show')!;
    expect(s.connect(list, chat), isNull);
    expect(s.connect(chat, show), isNull);
    await s.run();
    expect(s.status, startsWith('Finished'), reason: s.status);
    expect(s.nodeProgress.value[chat], (2, 3));
  });

  test('text and picture workflow runs end to end', () async {
    fake.png = await tinyPng();
    s.newWorkflow();
    final start = s.addNode('trigger.manual')!;
    final tpl = s.addNode('text.template', data: {'template': 'a poster of {a}'})!;
    final make = s.addNode('ai.image')!;
    final rot = s.addNode('pic.rotate')!;
    final show = s.addNode('out.show')!;
    final upper = s.addNode('text.upper')!;
    final show2 = s.addNode('out.show')!;
    expect(s.connect(start, tpl), isNull);
    expect(s.connect(tpl, make), isNull);
    expect(s.connect(make, rot), isNull);
    expect(s.connect(rot, show), isNull);
    expect(s.connect(tpl, upper), isNull);
    expect(s.connect(upper, show2), isNull);
    expect(s.connect(upper, rot), isNotNull, reason: 'text can not feed a picture input');
    await s.run(input: 'cats');
    expect(s.status, startsWith('Finished'), reason: s.status);
    final pic = s.results.map((r) => r.value).whereType<StudioImage>().single;
    final decoded = await (await ui.instantiateImageCodec(pic.bytes)).getNextFrame();
    expect([decoded.image.width, decoded.image.height], [2, 4], reason: 'rotated a quarter turn');
    expect(s.results.map((r) => r.value), contains('A POSTER OF CATS'));
  });

  test('step mode and cancel', () async {
    fake.png = await tinyPng();
    s.newWorkflow();
    final a = s.addNode('in.text', data: {'text': 'hi'})!;
    final b = s.addNode('out.show')!;
    s.connect(a, b);
    final done = s.run(step: true);
    await pumpEventQueue();
    expect(s.pausedAt, isNotNull);
    s.stepNext();
    await pumpEventQueue();
    s.stepNext();
    await done;
    expect(s.results.single.value, 'hi');

    final c = s.addNode('ai.image')!;
    final d = s.addNode('out.show')!;
    s.connect(c, d);
    fake.hold = Completer<void>();
    final running = s.run();
    await pumpEventQueue();
    s.cancel();
    fake.hold!.complete();
    await running;
    expect(s.status, 'Stopped.');
  });

  test('voice builds, wires, sets, saves and runs a workflow', () async {
    final v = StudioVoice(s);
    s.screenOpen = true;
    expect(await v.handle('new workflow'), contains('new workflow'));
    expect(await v.handle('add ask haley'), 'Added Ask Haley as step 3.');
    expect(await v.handle('connect 1 to 3'), 'Connected step 1 to step 3.');
    expect(await v.handle('connect 3 to 2'), 'Connected step 3 to step 2.');
    expect(await v.handle('set the instruction of step 3 to Make it Short'), contains('Make it Short'));
    expect(await v.handle('save the workflow as Shorten'), 'Saved the workflow as Shorten.');
    s.screenOpen = false;
    expect(v.wants('what time is it'), isFalse);
    expect(await v.handle('run workflow shorten with hello there'), 'Running Shorten.');
    await pumpEventQueue(times: 50);
    expect(fake.spoken.last, 'CHAT(Make it Short)');
  });

  test('old Studio text workflows import', () async {
    const wire = '{"version":2,"name":"Shout","output":"n2","nodes":['
        '{"id":"n1","operation":"trim","inputs":["input"],"contains":""},'
        '{"id":"n2","operation":"uppercase","inputs":["n1"],"contains":""}]}';
    expect(loadLegacyGraph(s, wire), isTrue);
    await s.run(input: '  hey ');
    expect(s.results.single.value, 'HEY');
  });

  test('ComfyUI habits: batches, seeds, reuse, bypass, queue, history, import and templates', () async {
    fake.png = await tinyPng();
    s.newWorkflow();
    final list = s.addNode('in.list', data: {'items': 'fox\nwhale'})!;
    final make = s.addNode('ai.image', data: {'seed': 7, 'seedMode': 'fixed'})!;
    final save = s.addNode('out.save')!;
    expect(s.connect(list, make), isNull);
    expect(s.connect(make, save), isNull);
    await s.run();
    expect(s.status, startsWith('Finished'), reason: s.status);
    expect(fake.seeds, [7, 8], reason: 'one picture per list item, seeds counting up');
    expect(fake.saved, 2);

    // Unchanged fixed-seed step is reused; the save step still runs.
    await s.run();
    expect(fake.seeds.length, 2);
    expect(fake.saved, 4);

    // Increment moves the seed after the run.
    s.setField(make, 'after each run', 'increment');
    await s.run();
    expect(fake.seeds.sublist(2), [7, 8]);
    expect(s.controller.graph.nodes[make]!.data['seed'], 8);

    // Bypass passes the text straight through.
    s.newWorkflow();
    final a = s.addNode('in.text', data: {'text': 'quiet'})!;
    final up = s.addNode('text.upper')!;
    final show = s.addNode('out.show')!;
    s.connect(a, up);
    s.connect(up, show);
    s.toggleBypass(up);
    await s.run();
    expect(s.results.single.value, 'quiet');
    s.toggleBypass(up);

    // Queue: a second run waits for the first, then both land in history.
    fake.hold = Completer<void>();
    final pic = s.addNode('ai.image', data: {'seedMode': 'randomize'})!;
    s.connect(a, pic);
    final first = s.enqueue();
    await pumpEventQueue();
    final second = s.enqueue(input: 'later');
    expect(s.queue.length, 1);
    fake.hold!.complete();
    await first;
    await second;
    expect(s.queue, isEmpty);
    expect(s.history.length, greaterThanOrEqualTo(5));
    expect(s.results.map((r) => r.value), contains('QUIET'));

    // Export then import round trip; an old TextGraph also imports.
    final json = s.exportJson();
    s.newWorkflow();
    expect(s.importJson(json), startsWith('Imported'));
    expect(s.ordered.length, 4);
    expect(s.importJson('not json'), 'That text is not a workflow.');

    // Logic nodes.
    s.newWorkflow();
    final n1 = s.addNode('in.number', data: {'value': 6})!;
    final m = s.addNode('logic.math', data: {'op': '×', 'b': '7'})!;
    final cmp = s.addNode('logic.compare', data: {'op': 'more than', 'b': '40'})!;
    final out = s.addNode('out.show')!;
    s.connect(n1, m);
    s.connect(m, cmp);
    s.connect(cmp, out);
    await s.run();
    expect(s.results.single.value, 'true');

    // Every template builds a runnable graph within the limits.
    for (final t in studioTemplates) {
      applyTemplate(s, t);
      expect(s.ordered.length, greaterThan(1), reason: t.name);
      expect(s.controller.graph.connections, isNotEmpty, reason: t.name);
    }
  });

  test('voice queue, bypass, templates and rename', () async {
    final v = StudioVoice(s);
    s.screenOpen = true;
    expect(await v.handle('list the templates'), contains('Sound effect'));
    expect(await v.handle('load the sound effect template'), contains('Sound effect'));
    expect(await v.handle('bypass step 2'), contains('bypassed'));
    expect(s.isBypassed(s.ordered[1]), isTrue);
    expect(await v.handle('collapse step 1'), 'Folded step 1.');
    expect(await v.handle('save the workflow as Boom'), 'Saved the workflow as Boom.');
    expect(await v.handle('rename the workflow boom to Bang'), 'Renamed Boom to Bang.');
    expect(s.savedNames, ['Bang']);
  });

  test('audit fixes: queue keeps edits, safe import, history media, new nodes', () async {
    fake.png = await tinyPng();
    final dir = await Directory.systemTemp.createTemp('studio_hist');
    addTearDown(() => dir.delete(recursive: true));
    s = StudioSession(services: fake, historyDir: () async => dir);
    await s.load();

    // A queued snapshot runs on a hidden copy; the owner's edits stay on the canvas.
    s.newWorkflow();
    final t1 = s.addNode('in.text', data: {'text': 'first'})!;
    final img = s.addNode('ai.image', data: {'seedMode': 'randomize'})!;
    final sh = s.addNode('out.show')!;
    s.connect(t1, img);
    s.connect(img, sh);
    fake.hold = Completer<void>();
    final a = s.enqueue();
    await pumpEventQueue();
    s.setField(t1, 'text', 'second');
    final b = s.enqueue();
    final extra = s.addNode('text.upper')!;
    fake.hold!.complete();
    await a;
    await b;
    expect(s.controller.graph.nodes[extra], isNotNull, reason: 'edit made during the queue survives');
    expect(s.controller.graph.nodes[t1]!.data['text'], 'second');
    expect(s.history.first.pictures, hasLength(1));
    expect(File(s.history.first.pictures.single).existsSync(), isTrue);

    expect(s.history.first.results, isNotEmpty);
    expect(s.history.first.results.every((r) => r.value is String), isTrue,
        reason: 'saved pictures must not survive eviction through result references');

    // History reloads pictures from storage after a restart.
    final again = StudioSession(services: fake, historyDir: () async => dir);
    await again.load();
    expect(await again.historyPictures(0), hasLength(1));
    expect(await again.openHistory(0), startsWith('Loaded'));
    expect(again.results.any((r) => r.value is List && (r.value as List).first is StudioImage), isTrue);

    // A bad import leaves the open workflow alone.
    final before = s.encode();
    expect(s.importJson('{"version":2,"name":"X","output":"n1","nodes":[{"id":"n1","operation":"run-code","inputs":["input"],"contains":""}]}'),
        isNot(startsWith('Imported')));
    expect(s.encode(), before);

    // New nodes.
    s.newWorkflow();
    final mic = s.addNode('in.mic')!;
    final tr = s.addNode('ai.translate', data: {'language': 'french', 'from': 'spanish'})!;
    final file = s.addNode('out.file', data: {'name': 'notes', 'format': 'pdf'})!;
    final jar = s.addNode('tool.jarvis', data: {'command': 'open my music app'})!;
    s.connect(mic, tr);
    s.connect(tr, file);
    s.connect(file, jar);
    await s.run();
    expect(s.status, startsWith('Finished'), reason: s.status);
    expect(fake.files, ['notes.pdf']);
    expect(fake.jarvis, ['open my music app']);
    expect(s.results.single.value, 'Saved notes.pdf');

    // Late custom nodes are refused instead of half-working.
    expect(
      registerStudioNode(StudioNodeSpec(type: 'x.late', label: 'Late', category: 'Tools', icon: Icons.abc, description: '', exec: (c, r) async {})),
      isFalse,
    );
  });

  test('lazy branches, reroute, workflow inside PNG, picker and sealed scripts', () async {
    fake.png = await tinyPng();
    // If contains: the untaken branch's model step is skipped.
    s.newWorkflow();
    final start = s.addNode('trigger.manual')!;
    final yes = s.addNode('ai.chat', data: {'instruction': 'YES'})!;
    final no = s.addNode('ai.translate')!;
    final iff = s.addNode('text.if', data: {'contains': 'cat'})!;
    final dot = s.addNode('util.reroute')!;
    final show = s.addNode('out.show')!;
    expect(s.connect(start, iff, inPort: 'text'), isNull);
    expect(s.connect(start, yes), isNull);
    expect(s.connect(start, no), isNull);
    expect(s.connect(yes, iff, inPort: 'then'), isNull);
    expect(s.connect(no, iff, inPort: 'else'), isNull);
    expect(s.connect(iff, dot), isNull);
    expect(s.connect(dot, show), isNull);
    await s.run(input: 'a cat');
    expect(s.status, startsWith('Finished'), reason: s.status);
    expect(s.results.single.value, startsWith('CHAT(YES'));
    expect(s.log.any((l) => l.contains('skipped')), isTrue);
    await s.run(input: 'a dog');
    expect(s.results.single.value, '[english>spanish] a dog');

    // Saved PNGs carry the workflow; importing the picture restores it.
    s.newWorkflow();
    final pick = s.addNode('in.gallery')!;
    final save = s.addNode('out.save')!;
    s.connect(pick, save);
    s.name = 'Keeper';
    await s.run();
    expect(s.status, startsWith('Finished'), reason: s.status);
    final saved = fake.savedPictures.last.bytes;
    expect(readWorkflow(saved), contains('"Keeper"'));
    expect(await (await ui.instantiateImageCodec(saved)).getNextFrame(), isNotNull, reason: 'still a valid PNG');
    s.newWorkflow();
    expect(s.importPicture(saved), startsWith('Imported Keeper'));
    expect(s.ordered.map((n) => n.type), ['in.gallery', 'out.save']);
    expect(s.importPicture(fake.png), 'That picture has no workflow inside it.');

    // Script steps stay off until the owner allows them.
    s.newWorkflow();
    final txt = s.addNode('in.text', data: {'text': 'hi'})!;
    final js = s.addNode('tool.script')!;
    final out = s.addNode('out.show')!;
    s.connect(txt, js);
    s.connect(js, out);
    await s.run();
    expect(s.status, contains('Allow Script steps'));
    await s.saveSettings(s.settings.copyWith(scripts: true));
    await s.run();
    expect(s.results.single.value, 'JS(hi)');
  });

  test('every Studio step has a skill book entry', () {
    final ids = HaleySkillBook.all.map((x) => x.id).toSet();
    final missing = [for (final sp in studioCatalog) if (!ids.contains('studio.node.${sp.type}')) sp.type];
    expect(missing, isEmpty, reason: 'add skill entries for: ${missing.join(', ')}');
  });

  testWidgets('Studio history asks before removing reviewed runs', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    s.history.add(StudioHistoryEntry('Run to review', DateTime(2026), 'Done', [], '{}'));
    await tester.pumpWidget(MaterialApp(home: PipelineStudioScreen(session: s)));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Run history'));
    await tester.pumpAndSettle();
    final clear = find.text('Clear Studio history');
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(find.text('Clear Studio run history?'), findsOneWidget);
    expect(s.history, hasLength(1));
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(s.history, hasLength(1));
    await tester.tap(clear);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear reviewed runs'));
    await tester.pumpAndSettle();
    expect(s.history, isEmpty);
  });

  testWidgets('Studio screen opens, runs, and shows results', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 860));
    s.newWorkflow();
    final a = s.addNode('in.text', data: {'text': 'hello'})!;
    final b = s.addNode('out.show')!;
    s.connect(a, b);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: PipelineStudioScreen(session: s)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(s.screenOpen, isTrue);
    await tester.runAsync(() => s.run());
    await tester.pump();
    expect(find.textContaining('hello'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}