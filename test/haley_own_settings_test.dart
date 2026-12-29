import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_own_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final phone = <String, Object?>{};
  String? idOf(String said) => HaleyOwnSettings.parse(said)?.setting.id;
  Object? valueOf(String said) => HaleyOwnSettings.parse(said)?.value;
  Future<String?> say(String said) async => (await HaleyOwnSettings.instance.answer(said))?.spoken;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyOwnSettings.locked = () => false;
    const knowledge = MethodChannel('haley/knowledge');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      if (call.method != 'setPhotoIndex') return null;
      final enabled = (call.arguments as Map)['enabled'] as bool;
      await (await SharedPreferences.getInstance()).setBool('haley_photo_search', enabled);
      return {'status': 'OK'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(knowledge, null));
    phone
      ..clear()
      ..addAll({'mode': 'AUTOMATIC', 'seconds': 8, 'unlocked': false, 'quiet': true, 'working': true, 'edgeGlow': true, 'playbackSound': false});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (call) async {
      switch (call.method) {
        case 'followUp':
          return phone;
        case 'setFollowUp':
          phone.addAll((call.arguments as Map).cast<String, Object?>());
          return phone;
        case 'playbackSound':
          return {'on': phone['playbackSound'], 'available': phone['noCapture'] != true};
        case 'setPlaybackSound':
          phone['playbackSound'] = call.arguments;
        case 'edgeGlow':
          return phone['edgeGlow'];
        case 'setEdgeGlow':
          if (phone['stuck'] != true) phone['edgeGlow'] = call.arguments;
      }
      return null;
    });
  });

  test("the owner's own sentence sets the listening time", () async {
    const said = "Please Please set the Automatic listening time to 3 seconds.";
    expect(HaleyOwnSettings.wants(said), isTrue);
    expect(await say(said), 'I keep listening for 3 seconds after each reply.');
    expect((phone['mode'], phone['seconds']), ('FIXED', 3));
    expect(await say('set the listening time to at least twelve seconds'), startsWith('I keep listening for at least 12 seconds'));
    expect(phone['mode'], 'AT_LEAST');
    expect(await say('set automatic listening to automatic'), contains('learn how long by myself'));
    expect(await say('turn off follow up listening'), startsWith('I stop listening after each reply'));
    expect(phone['mode'], 'OFF');
    expect(await say('keep listening for 5 seconds after you answer'), 'I keep listening for 5 seconds after each reply.');
    expect(await say('set the listening time to 90 seconds'), contains('3 to 30 seconds'));
    expect(phone['seconds'], 5);
  });

  test('flip to silence scopes the actual timer switch before turning it on', () async {
    const key = 'haley_timer_gestures';
    final prefs = await SharedPreferences.getInstance();
    expect(idOf('turn on flip to silence'), key);
    expect(await say('turn on flip to silence'), contains('Haley’s ringing timers'));
    expect(prefs.getBool(key), isNot(true));
    expect(await say('yes'), contains('on'));
    await prefs.reload();
    expect(prefs.getBool(key), isTrue);
    expect(await say('turn off flip to silence'), contains('off'));
    await prefs.reload();
    expect(prefs.getBool(key), isFalse);
    expect(idOf('turn on flip to silence incoming calls'), isNull);
    expect(idOf('turn on flip to silence all notifications'), isNull);
  });

  test('every switch on a settings screen answers to its own title', () {
    // Not a setting of hers: one choice inside a download or an editor that is open.
    const notSettings = {'Wi-Fi only'};
    // Own pages with their own list by voice or by hand: see the reason beside each.
    const elsewhere = {
      'Connected accounts', // an account is connected with the owner's own sign-in
      'Compare hearing models', // the hearing test on the model page, with nothing to say it to
      'Keep the shell without Wi-Fi', // a set-up step of the shell, on its page
    };
    final titles = <String, String>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = f.readAsStringSync();
      for (final m in RegExp(r'SwitchListTile(?:\.adaptive)?\(').allMatches(text)) {
        final end = text.indexOf('onChanged', m.end);
        final part = text.substring(m.end, end < 0 ? text.length : end);
        final t = RegExp('title:\\s*(?:const\\s+)?Text\\(\\s*(?:\'((?:[^\'\\\\]|\\\\.)*)\'|"([^"]*)")').firstMatch(part);
        final title = (t?[1] ?? t?[2])?.replaceAll(r"\'", "'");
        if (title != null && !title.contains(r'$')) titles[title] = f.path;
      }
    }
    expect(titles.length, greaterThan(30));
    final missing = [
      for (final e in titles.entries)
        if (!notSettings.contains(e.key) && !elsewhere.contains(e.key) && HaleyOwnSettings.named('your ${e.key}') == null && !HaleyOwnSettings.ownCheck.contains(HaleyOwnSettings.plain(e.key)))
          '${e.key} (${e.value})',
    ];
    expect(missing, isEmpty, reason: 'a switch with no voice command: add it to HaleyOwnSettings.all');
  });

  test('each name belongs to one setting, and each can be switched by all of its names', () {
    final seen = <String, String>{};
    for (final s in HaleyOwnSettings.all) {
      for (final n in s.names) {
        expect(n, HaleyOwnSettings.plain(n));
        expect(seen[n], isNull, reason: '$n: ${seen[n]} and ${s.id}');
        seen[n] = s.id;
        if (s.choices.isEmpty) {
          expect((idOf('turn off your $n'), valueOf('turn off your $n')), (s.id, false), reason: n);
          expect((idOf('Haley, can you turn your $n on please'), valueOf('turn your $n on')), (s.id, true), reason: n);
        }
      }
    }
    expect({for (final s in HaleyOwnSettings.all) s.id}.length, HaleyOwnSettings.all.length);
  });

  test("the phone's own things and ordinary talk are left alone", () {
    for (final said in [
      'turn on the flashlight', 'turn off bluetooth', 'turn on dark mode', 'set a timer for 3 seconds', 'set the volume to 3', 'turn off my 5:30 alarm',
      'turn off the lights', 'turn the battery saver on', 'set my alarm for 6', 'close apps', 'what is the battery at', 'is my battery on', 'change the tone',
      'make jokes about cats', 'tell me a joke', 'set the brightness to 30 percent', 'turn on location', 'is the store open', 'is online banking safe', 'make a workflow',
      'turn on do not disturb', 'switch to my other card', 'change my character', 'what is my morning briefing', 'start recording', 'stop listening',
    ]) {
      expect(HaleyOwnSettings.wants(said), isFalse, reason: '$said: ${idOf(said)}');
    }
  });

  test('she says what the setting reads, not what was asked', () async {
    expect(await say('is the edge glow on'), 'The edge glow is on.');
    expect(await say('turn on the edge glow'), 'The edge glow is already on.');
    expect(await say('turn off the edge glow'), 'The edge glow is off.');
    phone['stuck'] = true;
    expect(await say('turn on the edge glow'), 'I could not change that. The edge glow is off.');
    phone['noCapture'] = true;
    expect(await say('turn on sound removal'), 'This phone cannot take its own sound out of my microphone.');
    expect(phone['playbackSound'], false);
  });

  test('switches and choices are kept, and the lock screen changes nothing', () async {
    expect(await say('turn on online mode'), contains('Shall I?'));
    expect(await say('yes please'), 'Online features are on.');
    expect(await say('enable photo search'), 'Photo search is on.');
    expect(await say('make your personality friendly'), 'My personality is set to companion.');
    expect(await say('set your formality to casual'), 'My formality is set to casual.');
    expect(await say('set your formality to purple'), 'My formality can be casual, balanced or formal. I left it unchanged.');
    expect(await say('type codes automatically'), isNull);
    expect(await say('turn on typing codes automatically'), startsWith('Turn on typing codes first'));
    final p = await SharedPreferences.getInstance();
    expect((p.getBool('haley_online_allowed'), p.getBool('haley_photo_search')), (true, true));
    HaleyOwnSettings.locked = () => true;
    expect(await say('turn off photo search'), startsWith('Unlock your phone'));
    expect(p.getBool('haley_photo_search'), true);
  });

  test('her own screen makes a long-job helper and is not told the phone is locked by it', () async {
    HaleyHeadlessTurn();
    expect(HaleyHeadlessTurn.cardUnlocked, isFalse);
    expect(await say('turn off the edge glow'), isNot(contains('Unlock')));
    expect(phone['edgeGlow'], false);
  });

  test('a switch something else needs: a yes turns it on and goes on with it', () async {
    phone['edgeGlow'] = false;
    expect(HaleyOwnSettings.offer('edgeGlow', 'Shall I turn it on?', then: () async => 'And done.'), startsWith('Shall I'));
    expect(HaleyOwnSettings.wants('yes'), isTrue);
    expect(await say('yes'), 'And done.');
    expect(phone['edgeGlow'], true);
    phone['edgeGlow'] = false;
    HaleyOwnSettings.offer('edgeGlow', 'Shall I turn it on?', then: () async => fail('not after a no'));
    expect(await say('no'), 'Okay, I left it as it was.');
    expect(phone['edgeGlow'], false);
  });

  test('loosening a protection is read back and waits for a yes to that very one', () async {
    final p = await SharedPreferences.getInstance();
    bool on(String k, bool otherwise) => p.getBool(k) ?? otherwise;
    for (final (said, key, open) in [
      ('turn off asking before sensitive actions', 'confirm_risky_actions', false),
      ('turn on direct calls', 'haley_call_direct', true),
      ('turn on online features', 'haley_online_allowed', true),
      ('turn off privacy mode', 'local_first_privacy_mode', false),
    ]) {
      await p.setBool(key, !open);
      expect(await say(said), endsWith('Shall I?'), reason: said);
      expect(on(key, !open), !open, reason: said);
      expect(await say('no thanks'), 'Okay, I left it as it was.');
      expect(HaleyOwnSettings.wants('yes'), isFalse, reason: 'already answered');
      await say(said);
      // Something else is said: the yes after it is for that.
      expect(HaleyOwnSettings.wants('what time is it'), isFalse);
      expect(HaleyOwnSettings.wants('yes'), isFalse);
      await say(said);
      HaleyOwnSettings.locked = () => true;
      expect(await say('yes'), startsWith('Unlock'));
      HaleyOwnSettings.locked = () => false;
    const knowledge = MethodChannel('haley/knowledge');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      if (call.method != 'setPhotoIndex') return null;
      final enabled = (call.arguments as Map)['enabled'] as bool;
      await (await SharedPreferences.getInstance()).setBool('haley_photo_search', enabled);
      return {'status': 'OK'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(knowledge, null));
      expect(on(key, !open), !open, reason: said);
      await say(said);
      HaleyOwnSettings.clock = () => DateTime.now().add(const Duration(minutes: 2));
      expect(HaleyOwnSettings.wants('yes'), isFalse, reason: 'too late');
      HaleyOwnSettings.clock = DateTime.now;
      await say(said);
      // Her name, or "please", beside a yes is fine; by itself it is none.
      for (final (word, yes) in [('Haley', false), ('please', false), ('Haley, please', false), ('yes, Haley', true), ('Haley, yes please', true)]) {
        await say(said);
        expect(HaleyOwnSettings.wants(word), yes, reason: word);
      }
      await say(said);
      expect(HaleyOwnSettings.wants('yes'), isTrue);
      await say('yes');
      expect(on(key, !open), open, reason: said);
      // Tightening is at once.
      expect(await say(open ? said.replaceFirst('turn on', 'turn off') : said.replaceFirst('turn off', 'turn on')), isNot(contains('Shall I')));
      expect(on(key, open), !open, reason: said);
    }
    await say('turn on direct calls');
    await say("yes, and don't ask again");
    await p.setBool('haley_call_direct', false);
    expect(await say('turn on direct calls'), 'Placing calls directly is on.');
    // That was for calls only: the others still ask.
    await p.setBool('local_first_privacy_mode', true);
    expect(await say('turn off privacy mode'), endsWith('Shall I?'));
    await say('no');
  });

  test("every protection has its own don't ask again", () {
    for (final id in HaleyOwnSettings.loosens.keys.where((id) => id != 'haley_online_allowed')) {
      expect(HaleyApprovals.feature('settings.$id'), isNotNull, reason: id);
    }
  });

  test("the owner's check is never switched by voice", () async {
    for (final said in ["turn off check it's me", 'turn on tap allow for me', 'enable buy by saying it twice']) {
      expect(await say(said), contains('only in Permissions'), reason: said);
    }
  });

  test('on the wake card the question and its yes are two ordinary turns', () async {
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = false);
    final card = HaleyHeadlessTurn();
    expect((await card.run('turn on direct calls'))['spoken'], endsWith('Shall I?'));
    expect((await card.run('yes'))['spoken'], 'Placing calls directly is on.');
    expect((await card.run('set the automatic listening time to 3 seconds'))['spoken'], 'I keep listening for 3 seconds after each reply.');
    expect((await card.run('turn on online features'))['spoken'], endsWith('Shall I?'));
    expect((await card.run('yes'))['spoken'], 'Online features are on.');
  });

  test('both surfaces answer it, before anything that could take the words', () {
    const said = 'set the automatic listening time to 3 seconds';
    for (final card in [true, false]) {
      expect(firstSliceAnswerers(withoutScreen: card).firstWhere((a) => a.wants(said)).answerer.name, 'own_settings');
    }
    HaleyOwnSettings.locked = () => false;
    const knowledge = MethodChannel('haley/knowledge');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      if (call.method != 'setPhotoIndex') return null;
      final enabled = (call.arguments as Map)['enabled'] as bool;
      await (await SharedPreferences.getInstance()).setBool('haley_photo_search', enabled);
      return {'status': 'OK'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(knowledge, null));
  });
}
