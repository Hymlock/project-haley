import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_arrival.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_companion_commands.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_experience.dart';

import 'support/haley_both_ways.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyNameMatch.instance.clear();
    HaleyQuestions.instance.clear();
  });
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/companion');
  final calls = <String>[];
  Map<String, Object> reply(String m) => switch (m) {
        'whoIsCalling' => {'status': 'OK', 'caller': 'Sam Lee'},
        'prepareNotificationClear' => {'status': 'CONFIRM', 'count': 4, 'token': 'fixture-approval'},
        'clearNotifications' => {'status': 'OK', 'count': 4},
        'paste' => {'status': 'NO_FIELD'},
        _ => {'status': 'FAILED'},
      };

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return reply(call.method);
    });
  });

  final book = [
    const ContactInfo('Sam Lee', phones: ['555 0100'], emails: ['sam@example.com']),
    const ContactInfo('Samantha Cole', phones: ['555 0199']),
  ];

  HaleyCompanionCommands make({List<String>? launched, List<String>? clip}) => HaleyCompanionCommands(
        channel: channel,
        contacts: (n) async => book.where((c) => c.name.toLowerCase().contains(n.toLowerCase())).toList(),
        launch: (a, e) async {
          launched?.add('$a ${e['name']} ${e['phone']}');
          return true;
        },
        readClipboard: () async => clip?.lastOrNull,
        writeClipboard: (t) async => clip?.add(t),
        lastReply: () => 'The meeting is at 3.',
      );

  test('a website contact form is not a person named Form', () {
    expect(HaleyCompanionCommands.wants('add a contact form'), isFalse);
    expect(HaleyCompanionCommands.wants('create a contact form'), isFalse);
    expect(HaleyCompanionCommands.wants('add a contact named Form'), isTrue);
  });

  test('contact lookup, ambiguity and adding a contact', () async {
    final c = make();
    expect((await c.answer("What's Sam Lee's number?"))!.spoken, 'Sam Lee: 555 0100.');
    expect((await c.answer('what is the email address for sam lee'))!.spoken, contains('sam@example.com'));
    expect((await c.answer("what's sam's number"))!.spoken, 'Did you mean Sam Lee or Samantha Cole?');
    expect(await HaleyNameMatch.instance.reply('Sam Lee'), startsWith('Sam Lee: 555 0100.'));
    expect((await c.answer('do I have Jo in my contacts'))!.spoken, contains('did not find'));
    final launched = <String>[];
    final r = await make(launched: launched).answer('add Alex Kim to my contacts with 555-0123');
    expect(r!.spoken, contains('tap Save'));
    expect(launched.single, 'android.intent.action.INSERT Alex Kim 5550123');
  });

  test('a stale contact lookup does not offer names or place a call', () async {
    final started = Completer<void>();
    final contacts = Completer<List<ContactInfo>>();
    var active = true;
    var placed = 0;
    final companion = HaleyCompanionCommands(
        contacts: (_) {
          started.complete();
          return contacts.future;
        },
        place: (_, {required direct, required endFirst}) async {
          placed++;
          return null;
        });
    final pending = companion.call('call Sam', stillActive: () => active);
    await Future.any<void>([started.future, pending.then((_) { fail('contact lookup not exercised'); })]);
    active = false;
    contacts.complete(book);
    expect((await pending)?.spoken, contains('request ended'));
    expect(HaleyNameMatch.instance.choices, isEmpty);
    expect(placed, 0);
  });

  test('a contact choice from an ended call turn cannot place a call', () async {
    var active = true;
    var placed = 0;
    final companion = HaleyCompanionCommands(
        contacts: (_) async => const [
          ContactInfo('Sam Lee', phones: ['5550100']),
          ContactInfo('Sam Jones', phones: ['5550101']),
        ],
        place: (_, {required direct, required endFirst}) async {
          placed++;
          return null;
        });
    await companion.call('call Sam', stillActive: () => active);
    expect(HaleyNameMatch.instance.choices, contains('Sam Lee'));
    active = false;
    expect(await HaleyNameMatch.instance.reply('Sam Lee'), contains('request ended'));
    expect(placed, 0);
  });

  test('caller identity never reaches an already locked or a newly locked turn', () async {
    final c = make();
    final started = Completer<void>();
    final response = Completer<Map<String, String>>();
    addTearDown(() {
      if (!response.isCompleted) response.complete({});
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (!started.isCompleted) started.complete();
      return response.future;
    });
    final alreadyLocked = runZoned(
      () => c.answer("who's calling"),
      zoneValues: {HaleyExperience.lockedZoneKey: true},
    );
    await Future.any<void>([
      alreadyLocked.then<void>((r) => expect(r!.spoken, contains('Unlock'))),
      started.future.then<void>((_) => fail('A locked turn asked for the caller')),
    ]);
    expect(calls, isEmpty);

    var locked = false;
    final pending = runZoned(
      () => c.answer("who's calling"),
      zoneValues: {HaleyExperience.lockedZoneKey: () => locked},
    );
    await started.future;
    locked = true;
    response.complete({'status': 'OK', 'caller': 'Private test name'});
    final r = await pending;
    expect(r!.spoken, contains('Unlock'));
    expect(r.spoken, isNot(contains('Private test name')));
  });

  test('who is calling, clear notifications, clipboard', () async {
    final clip = <String>[];
    final c = make(clip: clip);
    expect((await c.answer("who's calling"))!.spoken, 'Sam Lee is calling.');
    expect((await c.answer('clear my notifications'))!.spoken, contains('Clear these 4 notifications'));
    expect(calls, ['whoIsCalling', 'prepareNotificationClear']);
    expect((await c.answer('yes'))!.spoken, 'Cleared 4 notifications.');
    expect((await c.answer('copy that'))!.spoken, 'Copied.');
    expect(clip.single, 'The meeting is at 3.');
    expect((await c.answer("what's on my clipboard"))!.spoken, contains('The meeting is at 3.'));
    expect((await c.answer('paste it here'))!.spoken, contains('Tap the box'));
    expect(calls, ['whoIsCalling', 'prepareNotificationClear', 'clearNotifications', 'paste']);
  });

  test('the app and wake card use the same private live caller check', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var checked = 0;
    h.answers['haley/companion.whoIsCalling'] = (_) {
      checked++;
      return {'status': 'OK', 'caller': 'Example Person'};
    };
    await h.screen('who is calling');
    expect(h.spoken, 'Example Person is calling.');
    expect(h.asked, isEmpty);
    await h.card('who is calling');
    expect(h.spoken, 'Example Person is calling.');
    expect(h.result['privateRead'], isTrue);
    expect(h.result['privateKind'], 'notifications');
    await h.card('who is calling', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(checked, 2, reason: 'A locked wake card must not query the dialer.');
  });

  test('app and wake dismiss only after the owner replies to the reviewed count', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var prepared = 0;
    final sent = <Object?>[];
    h.answers['haley/companion.prepareNotificationClear'] = (_) => {
      'status': 'CONFIRM', 'count': 2, 'token': 'scope-' + (++prepared).toString(),
    };
    h.answers['haley/companion.clearNotifications'] = (args) {
      sent.add(args);
      return {'status': 'PARTIAL', 'count': 1};
    };
    for (final run in [h.screen, h.card]) {
      final before = sent.length;
      await run('clear my notifications');
      expect(h.spoken, contains('Clear these 2 notifications'));
      expect(sent, hasLength(before));
      await run('yes', fresh: false);
      expect(h.spoken, contains('Cleared 1 of 2'));
      expect(sent.last, {'token': 'scope-' + prepared.toString()});
    }
  });

  test('a yes submitted before the review cannot approve a later notification set', () async {
    final answer = HaleyAsk('yes', surface: AskSurface.screen, source: AskSource.ownerTyped);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final c = make();
    await c.answer('clear my notifications');
    final outcome = await answer.take(() => c.answer('yes'));
    expect(outcome!.spoken, contains('Nothing was cleared'));
    expect(calls, ['prepareNotificationClear']);
  });

  test('clear approval is one-shot and cannot survive a replaced question', () async {
    final c = make();
    final invoked = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel, (call) async {
      if (call.method == 'clearNotifications') {
        invoked.add(call.arguments);
        return {'status': 'CHANGED'};
      }
      return reply(call.method);
    });
    await c.answer('clear my notifications');
    HaleyQuestions.instance.clear();
    expect(await c.answer('yes'), isNull);
    expect(invoked, isEmpty);
    await c.answer('clear my notifications');
    expect((await c.answer('yes'))!.spoken, contains('notifications changed'));
    expect(invoked, [{'token': 'fixture-approval'}]);
    expect(await c.answer('yes'), isNull);
    expect(invoked, hasLength(1));
  });

  test('without its own clipboard it uses haley/companion, the same on the screen and the card', () async {
    final sent = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      sent.add(call.arguments);
      return switch (call.method) {
        'copy' => {'status': 'OK'},
        'clipboard' => {'status': 'OK', 'text': 'Gate code 4411'},
        _ => reply(call.method),
      };
    });
    final c = HaleyCompanionCommands(channel: channel, lastReply: () => 'Your train leaves at 6.');
    expect((await c.answer('copy that'))!.spoken, 'Copied.');
    expect((await c.answer("what's on my clipboard"))!.spoken, 'Your clipboard says: Gate code 4411');
    expect(calls, ['copy', 'clipboard']);
    expect(sent.first, 'Your train leaves at 6.');
    // Android hides the clipboard from a background app: said plainly, never guessed.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async =>
        call.method == 'clipboard' ? {'status': 'OK', 'text': ''} : {'status': 'FAILED'});
    final noText = (await c.answer('read my clipboard'))!.spoken;
    expect(noText, contains('I could not read any clipboard text'));
    expect(noText, isNot(contains('clipboard is empty')));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) async => null);
    expect((await c.answer('read my clipboard'))!.spoken, noText);
    expect((await c.answer('copy that'))!.spoken, 'I could not copy that.');
  });

  test('stays out of other commands', () {
    for (final t in ['call Mom', 'what is the number of planets', 'copy the file to taxes', 'text Sam that I am late']) {
      expect(HaleyCompanionCommands.wants(t), isFalse, reason: t);
    }
    expect(HaleySkillBook.match("what is Sam's phone number")?.id, 'phone.contacts');
  });

  test('outside the screen, "call" opens the dialer with the number; the owner presses call', () async {
    final c = make();
    for (final t in ['call Sam Lee', 'give Sam Lee a call', 'phone Sam Lee please', 'dial 555 0100']) {
      expect(HaleyCompanionCommands.wantsCall(t), isTrue, reason: t);
    }
    for (final t in ['call it a day', 'give me a hint', 'call me later', 'what is a function call']) {
      expect(HaleyCompanionCommands.wantsCall(t), isFalse, reason: t);
    }
    HaleyCompanionCommands.directCallsForTest = () async => false;
    final r = await c.call('call Sam Lee');
    expect(r!.result!['launch'], 'tel:5550100');
    expect(r.result!['directCall'], isNull);
    // "Place calls directly" on: the card asks native to place it (native still dials
    // instead without the phone permission or while locked).
    HaleyCompanionCommands.directCallsForTest = () async => true;
    final placed = await c.call('call Sam Lee');
    expect((placed!.spoken, placed.result!['directCall']), ('Calling Sam Lee.', true));
    HaleyCompanionCommands.directCallsForTest = null;
    // The only Sam is certain; "no, I meant Samantha" puts it right and is remembered.
    expect((await c.call('call Sam'))!.result!['launch'], 'tel:5550100');
    expect(await HaleyNameMatch.instance.reply('no, I meant Samantha Cole'), contains('Samantha Cole'));
    expect(HaleyNameMatch.instance.takeDid()!['launch'], 'tel:5550199', reason: 'the pick really dials');
    expect((await c.call('call Sam'))!.result!['launch'], 'tel:5550199', reason: 'remembered');
    expect((await c.call('call Bob'))!.spoken, contains('did not dial'));
  });

  test('video call: Google Meet when installed, otherwise the dialer with the reason', () async {
    final c = make();
    for (final t in ['video call Sam Lee', 'start a video call with Sam Lee', 'call Sam Lee on video']) {
      expect(HaleyCompanionCommands.wantsCall(t), isTrue, reason: t);
    }
    final dialed = <String>[];
    HaleyCompanionCommands.videoForTest = (n) async {
      dialed.add(n);
      return true;
    };
    expect((await c.call('video call Sam Lee'))!.spoken, 'Starting a video call with Sam Lee in Google Meet.');
    expect(dialed, ['5550100']);
    HaleyCompanionCommands.videoForTest = (n) async => false;
    final r = await c.call('call Sam Lee on video');
    expect((r!.result!['launch'], r.spoken.contains('no standard way')), ('tel:5550100', true));
    HaleyCompanionCommands.videoForTest = null;
  });

  test('"whats Sams number" heard without apostrophes, and clearing the clipboard', () async {
    final clip = <String>['secret'];
    final c = make(clip: clip);
    expect((await c.answer('whats sam lees number'))!.spoken, contains('555 0100'));
    expect(HaleyCompanionCommands.wants('clear the clipboard'), isTrue);
    expect((await c.answer('clear the clipboard'))!.spoken, contains('cleared'));
    expect(clip.last, '');
  });
  test('copying selected words is its own request, and says what to do when nothing is selected', () async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const ch = MethodChannel('haley/companion');
    var status = 'OK';
    final calls = <String>[];
    m.setMockMethodCallHandler(ch, (c) async { calls.add(c.method); return {'status': status}; });
    addTearDown(() => m.setMockMethodCallHandler(ch, null));
    final api = HaleyCompanionCommands();
    for (final s in ['copy the selected text', 'copy what I selected', 'copy my selection', "copy what's highlighted", 'copy the text I highlighted']) {
      expect((await api.answer(s))?.spoken, startsWith('Copied what you selected'), reason: s);
    }
    expect(calls.toSet(), {'copySelected'});
    status = 'NOTHING';
    expect((await api.answer('copy the highlighted words'))!.spoken, contains('Hold your finger'));
    expect(HaleyCompanionCommands.wants('copy the selected files to my documents'), isFalse);
  });

  test('native paste refusals name the reason and never claim success', () async {
    const channel = MethodChannel('haley/companion');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final api = HaleyCompanionCommands(channel: channel);
    for (final item in {
      'PROTECTED_INPUT': 'yourself',
      'LOCKED': 'Unlock',
      'NEEDS_SCREEN_CONTROL': 'Screen Control',
      'NO_FIELD': 'Tap the box',
    }.entries) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'paste');
        return {'status': item.key};
      });
      final answer = await api.answer('paste here');
      expect(answer?.spoken, contains(item.value));
      expect(answer?.spoken, isNot(contains('Pasted')));
    }
  });

  test('on Haley own screen "call Sam" asks which one, and the pick is dialed from there', () async {
    HaleyCompanionCommands.directCallsForTest = () async => true;
    addTearDown(() => HaleyCompanionCommands.directCallsForTest = null);
    final placed = <(String, bool, bool)>[];
    final c = HaleyCompanionCommands(
      contacts: (_) async => [const ContactInfo('Sam Lee', phones: ['5550100']), const ContactInfo('Sam Cole', phones: ['5550200'])],
      place: (number, {required direct, required endFirst}) async {
        placed.add((number, direct, endFirst));
        return null;
      },
    );
    expect((await c.call('call Sam'))!.spoken, startsWith('Did you mean '));
    expect(placed, isEmpty);
    await HaleyNameMatch.instance.reply('Sam Lee');
    await HaleyNameMatch.instance.reply('no, I meant Sam Cole');
    expect(placed, [('5550100', true, false), ('5550200', true, true)]);
  });

  test('duplicate exact contacts and multiple numbers do not dial', () async {
    HaleyCompanionCommands.directCallsForTest = () async => true;
    addTearDown(() => HaleyCompanionCommands.directCallsForTest = null);
    for (final contacts in [
      [const ContactInfo('Test Person', phones: ['555 010 1234']),
       const ContactInfo('Test Person', phones: ['555 010 1235'])],
      [const ContactInfo('Test Person', phones: ['555 010 1234', '555 010 1235'])],
    ]) {
      final c = HaleyCompanionCommands(contacts: (_) async => contacts);
      final out = await c.call('call Test Person');
      expect(out!.spoken, startsWith('Did you mean '));
      expect(out.result?['launch'], isNull);
      expect(await HaleyNameMatch.instance.reply('1235'), isNotNull);
      expect(HaleyNameMatch.instance.takeDid()!['launch'], 'tel:5550101235');
    }
    final c = HaleyCompanionCommands(contacts: (_) async => [
      const ContactInfo('Test Person', phones: ['555 010 1234']),
    ]);
    var made = false;
    HaleyCompanionCommands.callMade = () async => made;
    addTearDown(() => HaleyCompanionCommands.callMade = HaleyArrival.callStarted);
    for (final name in ['call Test', 'call Person', 'call Test Person']) {
      expect((await c.call(name))!.result!['directCall'], isTrue, reason: '$name: the only one');
    }
    // Part of a word, or a name that only sounds like it: the dialer, until that call was made once.
    for (final name in ['call Tes', 'call Tesst']) {
      made = false;
      final out = (await c.call(name))!.result!;
      expect((out['launch'], out['directCall']), ('tel:5550101234', null), reason: name);
      await pumpEventQueue();
      expect((await c.call(name))!.result!['directCall'], isNull, reason: '$name: no call was made');
      made = true;
      await c.call(name);
      await pumpEventQueue();
      expect((await c.call(name))!.result!['directCall'], isTrue, reason: '$name: remembered');
    }
  });


}
