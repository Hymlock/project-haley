import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/system_control_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const people = [
    ContactHit(id: '1', name: 'Gabriel Stone', phone: '+1 (555) 010-2222'),
    ContactHit(id: '2', name: 'Sam Lee', phone: '5550103333'),
    ContactHit(id: '3', name: 'Sam Carter', phone: '5550104444'),
    ContactHit(id: '4', name: 'Mum', phone: null),
    ContactHit(id: '5', name: 'Alary Hill', phone: '5550105555'),
    ContactHit(id: '6', name: 'Rita Moss', phone: '5550106666'),
    ContactHit(id: '7', name: 'Rita Moss', phone: '+1 555 010 7777'),
    ContactHit(id: '8', name: 'Rita Moss', phone: '(555) 010-6666'),
    ContactHit(id: '9', name: 'José Ruiz', phone: '5550109999'),
  ];
  final sent = <String>[];
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sent.clear();
    HaleyMessageRoute.clear();
    HaleyMessageRoute.findForTest = (n) async =>
        [for (final p in people) if (p.name.toLowerCase().contains(n.toLowerCase())) p];
    HaleyMessageRoute.namesForTest = () async => [for (final p in people) p.name];
    HaleyMessageRoute.sendForTest = (to, body) async {
      sent.add('$to|$body');
      return true;
    };
  });
  tearDown(() {
    HaleyMessageRoute.findForTest = null;
    HaleyMessageRoute.namesForTest = null;
    HaleyMessageRoute.sendForTest = null;
    HaleyMessageRoute.clear();
  });

  test('a text to someone not in contacts is still a text when a sentence follows the name', () async {
    expect((await HaleyMessageRoute.answer('text Zebedee I am running late'))?.spoken, contains("couldn't find Zebedee"));
    expect(await HaleyMessageRoute.answer('text size bigger'), isNull);
    expect(sent, isEmpty);
  });

  test('forward the last text read out, with who it came from', () {
    HaleyMessageRoute.lastRead = const [];
    expect(HaleyMessageRoute.read('forward that to Sam'), isNull);
    HaleyMessageRoute.lastRead = [(from: 'Alary', words: 'The game starts at 7', chat: null)];
    final f = HaleyMessageRoute.read('forward that message to Sam Lee')!;
    expect((f.name, f.body), ('Sam Lee', 'From Alary: The game starts at 7'));
    HaleyMessageRoute.lastRead = const [];
  });

  test('the ways of asking are read, and other requests are left alone', () {
    expect(HaleyMessageRoute.read('send Gabriel a text')!.name, 'Gabriel');
    // Role-play wording (Dec 9): a colon after the name, spoken punctuation.
    final morgan = HaleyMessageRoute.read('Text Morgan: the spare key is with me')!;
    expect((morgan.name, morgan.body), ('Morgan', 'the spare key is with me'));
    final charlie = HaleyMessageRoute.read("Text Charlie, comma, I'm on my way, period")!;
    expect((charlie.name, charlie.body), ('Charlie', "I'm on my way"));
    expect(HaleyMessageRoute.read('Text Jamie that I will get groceries, and we need milk')!.body, 'I will get groceries, and we need milk');
    expect(HaleyMessageRoute.read('Can you send Gabriel a text saying I am on my way?')!.body, 'I am on my way');
    expect(HaleyMessageRoute.read('send a message to Sam Lee that dinner is at six')!.name, 'Sam Lee');
    expect(HaleyMessageRoute.read('text Gabriel that I will be late')!.body, 'I will be late');
    expect(HaleyMessageRoute.read('text Gabriel back that I will be late')!.name, 'Gabriel');
    for (final other in ['read my messages', 'text me', 'send me a message', 'message from mum', 'what time is it',
        'make me a picture of a deer', 'text to speech']) {
      expect(HaleyMessageRoute.read(other), isNull, reason: other);
    }
  });

  test('a complete request is read back word for word, and only yes sends it', () async {
    final a = await HaleyMessageRoute.answer('send Gabriel a text saying I am on my way');
    expect(a!.spoken, 'To Gabriel Stone: "I am on my way". Send it?');
    expect(a.launch, isNull);
    expect(sent, isEmpty);
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, 'Sent to Gabriel Stone.');
    expect(sent, ['+15550102222|I am on my way']);
  });

  test('no words yet: she asks, and the next words are the message as said', () async {
    expect((await HaleyMessageRoute.answer('send Gabriel a text'))!.spoken, 'What should the message to Gabriel Stone say?');
    expect((await HaleyMessageRoute.answer("I'll be there in ten minutes"))!.spoken,
        'To Gabriel Stone: "I\'ll be there in ten minutes". Send it?');
    expect((await HaleyMessageRoute.answer('send it'))!.spoken, 'Sent to Gabriel Stone.');
  });

  test('change, add and cancel at the read-back', () async {
    await HaleyMessageRoute.answer('text Gabriel that I am late');
    expect((await HaleyMessageRoute.answer('change it to I am early'))!.spoken, 'To Gabriel Stone: "I am early". Send it?');
    expect((await HaleyMessageRoute.answer('add see you soon'))!.spoken, 'To Gabriel Stone: "I am early. See you soon". Send it?');
    expect((await HaleyMessageRoute.answer('cancel'))!.spoken, "Okay, I didn't send anything.");
    expect(HaleyMessageRoute.waiting, isFalse);
    expect(sent, isEmpty);
  });

  test('a misheard name is asked about, and the pick is remembered (owner, Dec 8)', () async {
    for (final heard in ['Send Aileria text', 'I said send ailery a text', 'send a text to Elary']) {
      HaleyMessageRoute.clear();
      final a = await HaleyMessageRoute.answer(heard);
      expect(a!.spoken, contains('Alary Hill'), reason: heard);
    }
    HaleyMessageRoute.clear();
    expect((await HaleyMessageRoute.answer('send ailery a text'))!.spoken, "I couldn't find ailery. Did you mean Alary Hill?");
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, 'What should the message to Alary Hill say?');
    expect((await HaleyMessageRoute.answer('dinner is ready'))!.spoken, 'To Alary Hill: "Dinner is ready". Send it?');
    expect((await HaleyMessageRoute.answer('no'))!.spoken, "Okay, I didn't send anything.");
    // Next time the same hearing goes straight to her.
    expect((await HaleyMessageRoute.answer('text ailery saying hi'))!.spoken, 'To Alary Hill: "Hi". Send it?');
  });

  test('two people fit: she asks which one, and the answer picks', () async {
    expect((await HaleyMessageRoute.answer('text Sam that I am late'))!.spoken, 'Did you mean Sam Lee or Sam Carter?');
    expect((await HaleyMessageRoute.answer('the second one'))!.spoken, 'To Sam Carter: "I am late". Send it?');
  });

  test('asked which one, the owner names someone else: that person is looked up at once', () async {
    for (final (said, want) in [
      ('Gabriel Stone.', 'To Gabriel Stone: "I am late". Send it?'),
      ('No, I meant José Ruiz', 'To José Ruiz: "I am late". Send it?'),
      ('neither, Gabriel', 'To Gabriel Stone: "I am late". Send it?'),
      ('ailery hill', 'Alary Hill'),
    ]) {
      HaleyMessageRoute.clear();
      await HaleyMessageRoute.answer('text Sam that I am late');
      expect((await HaleyMessageRoute.answer(said))?.spoken, contains(want), reason: said);
    }
    for (final other in ['open the camera', 'what time is it', 'play music', 'Zebedee Quux']) {
      HaleyMessageRoute.clear();
      await HaleyMessageRoute.answer('text Sam that I am late');
      expect(await HaleyMessageRoute.answer(other), isNull, reason: other);
    }
    expect(sent, isEmpty);
  });

  test('a whole name close to one contact goes straight to the read-back', () async {
    for (final (said, who) in [
      ('text Gabrielle Stone saying hi', 'Gabriel Stone'),
      ('text Samm Lee saying hi', 'Sam Lee'),
      ('send Jose Ruis a text saying hi', 'José Ruiz'),
    ]) {
      HaleyMessageRoute.clear();
      expect((await HaleyMessageRoute.answer(said))!.spoken, 'To $who: "Hi". Send it?', reason: said);
    }
  });

  test('a request started over in mid-sentence puts no stray word in the message', () async {
    expect((await HaleyMessageRoute.answer('Send Gabriel send a text message'))!.spoken,
        'What should the message to Gabriel Stone say?');
  });

  test('at the read-back: change the words, the person, hear it again, or send', () async {
    Future<String> say(String s) async => (await HaleyMessageRoute.answer(s))!.spoken;
    for (final change in ['change it', 'Change the message.', "That's wrong", 'No, change it']) {
      HaleyMessageRoute.clear();
      await say('text Gabriel saying on my way');
      expect(await say(change), 'What should it say instead?', reason: change);
      expect(await say('running ten minutes late'), 'To Gabriel Stone: "Running ten minutes late". Send it?');
    }
    expect(await say('read it again'), 'To Gabriel Stone: "Running ten minutes late". Send it?');
    expect(await say('send it to Sam Lee instead'), 'To Sam Lee: "Running ten minutes late". Send it?');
    expect(await say('wrong person'), 'Who should it go to?');
    expect(await say('José Ruiz'), 'To José Ruiz: "Running ten minutes late". Send it?');
    expect(sent, isEmpty);
    for (final yes in ['Yes, send it.', 'Looks good', 'yeah go ahead and send it', 'Perfect, send it please', 'yes thank you']) {
      sent.clear();
      HaleyMessageRoute.clear();
      await say('text Gabriel saying hi');
      expect(await say(yes), 'Sent to Gabriel Stone.', reason: yes);
      expect(sent, ['+15550102222|Hi']);
    }
    for (final no in ['send a picture', 'sure is cold out', 'ok google']) {
      sent.clear();
      HaleyMessageRoute.clear();
      await say('text Gabriel saying hi');
      await HaleyMessageRoute.answer(no);
      expect(sent, isEmpty, reason: no);
    }
  });

  test('"Sent" is only said when the phone confirmed it', () async {
    HaleyMessageRoute.sendForTest = null;
    const channel = MethodChannel('com.privateagent/accessibility');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final (outcome, says, opens) in [
      ('sent', 'Sent to Gabriel Stone.', false),
      ('pending', 'Sending to Gabriel Stone.', false),
      ('failed', 'Nothing was sent.', true),
      (null, 'Nothing was sent.', true),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => outcome);
      await HaleyMessageRoute.answer('text Gabriel saying hi');
      final a = (await HaleyMessageRoute.answer('yes'))!;
      expect(a.spoken, startsWith(says), reason: '$outcome');
      expect(a.launch != null, opens, reason: '$outcome');
    }
  });

  test('name and words run together are split against the contacts', () async {
    expect((await HaleyMessageRoute.answer('text Sam Lee I am running late'))!.spoken, 'To Sam Lee: "I am running late". Send it?');
  });

  test('reply to the last text read out', () async {
    HaleyMessageRoute.lastRead = [(from: '+15550109999', words: '', chat: null)];
    expect((await HaleyMessageRoute.answer('reply to that saying on my way'))!.spoken, 'To +15550109999: "On my way". Send it?');
    HaleyMessageRoute.lastRead = const [];
  });

  test('sending refused: it opens in Messages for the owner to send', () async {
    HaleyMessageRoute.sendForTest = (_, __) async => false;
    await HaleyMessageRoute.answer('text Gabriel that hi');
    final a = await HaleyMessageRoute.answer('yes');
    expect(a!.launch.toString(), 'sms:+15550102222?body=Hi');
  });

  test('Android refuses SMS at confirmation: exact draft only, no silent retry', () async {
    HaleyMessageRoute.sendForTest = null;
    const channel = MethodChannel('com.privateagent/accessibility');
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return 'failed'; // Same result as Android when its SMS grant is absent.
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final draft = await HaleyMessageRoute.answer('text Gabriel saying I am on my way');
    expect(draft!.launch, isNull);
    expect(calls, isEmpty);

    final result = (await HaleyMessageRoute.answer('yes'))!;
    expect(calls, hasLength(1));
    expect(calls.single.method, 'sendSms');
    final sentWith = Map.of(calls.single.arguments as Map);
    expect(sentWith.remove('attempt'), isNotEmpty, reason: 'this one yes');
    expect(sentWith, {'to': '+15550102222', 'body': 'I am on my way', 'who': 'Gabriel Stone'});
    expect(result.launch!.scheme, 'sms');
    expect(result.launch!.path, '+15550102222');
    expect(result.launch!.queryParameters['body'], 'I am on my way');
    expect(result.spoken, contains('Nothing was sent'));
    expect(result.spoken, isNot(contains('it is open')));

    expect(await HaleyMessageRoute.answer('yes'), isNull);
    expect(calls, hasLength(1));
  });

  test('unknown person or no number: said plainly, nothing opens', () async {
    expect((await HaleyMessageRoute.answer('send Zed a text saying hi'))!.spoken, contains("couldn't find Zed"));
    expect((await HaleyMessageRoute.answer('send Mum a text saying hi'))!.spoken, contains('no phone number'));
    expect(await HaleyMessageRoute.answer('text size bigger'), isNull);
  });

  test('the request is read as a message by the router', () {
    for (final said in ['send Gabriel a text', 'can you send Gabriel a text saying hello', 'send a message to Sam',
        'Send Aileria text', 'I said send ailery a text']) {
      expect(JarvisIntent.fallback(said).type, JarvisIntentType.message, reason: said);
    }
  });

  test('two numbers for one name: she asks by the last digits, never picks the first', () async {
    expect((await HaleyMessageRoute.answer('text Rita Moss that I am late'))!.spoken,
        'Rita Moss has 2 numbers. The one ending 6 6 6 6 or 7 7 7 7?');
    expect(sent, isEmpty);
    expect((await HaleyMessageRoute.answer('the one ending 7777'))!.spoken, 'To Rita Moss: "I am late". Send it?');
    await HaleyMessageRoute.answer('yes');
    expect(sent, ['+15550107777|I am late']);
  });

  test('an accented name is found from plain speech', () async {
    final a = await HaleyMessageRoute.answer('text Jose Ruiz that I am here');
    expect(a!.spoken, isNot(contains("couldn't find")));
  });
}
