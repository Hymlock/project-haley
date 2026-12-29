// Connected accounts on the phone: chat apps read from notifications and answered through the
// notification's own reply button, only after the read-back and the owner's yes. The native
// side (HaleyChatReply.kt) is replaced by a fake channel with the same methods and statuses.
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_chat_reply.dart';
import 'package:private_agent/services/haley_owner_check.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_message_attachment.dart';
import 'package:private_agent/services/haley_home_reads.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/inbox_service.dart';
import 'package:private_agent/services/system_control_service.dart';

/// As HaleyChatReply.kt "choose": one app's choices, in the phone's own store.
Future<Map<String, Object>> _choose(Map a) async {
  final p = await SharedPreferences.getInstance();
  for (final (name, key) in const [('read', HaleyChatReply.keyRead), ('reply', HaleyChatReply.keyReply), ('astray', HaleyChatReply.keyAstray), ('tried', HaleyChatReply.keyTried), ('hands', HaleyChatReply.keyHands)]) {
    if (a[name] == null) continue;
    final had = {for (final x in (p.getString(key) ?? '').split(',')) if (x.isNotEmpty && x != a['package']) x};
    await p.setString(key, [...had, if (a[name] == true) a['package']].join(','));
  }
  return {'status': 'OK'};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/chat');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var status = 'OK';
  late List<Map<String, Object>> chats;
  final replies = <String>[], opened = <String>[];
  final smsSent = <String>[];
  String? held, before;
  var astray = false;
  var choosing = 'OK';
  DateTime? handed;
  final staged = <String>[], unstaged = <String>[];
  var approvals = 0, handing = 'OK', composing = 'OK';
  final composed = <String>[];
  final typed = <String>[]; // what the hands were told to send, once for each yes
  List<Map<String, Object>> screen = []; // what each go at the app's screen gives
  var control = true;
  const apps = [
    {'package': 'com.discord', 'app': 'Discord', 'sure': true, 'sms': false},
    {'package': 'ch.threema.app', 'app': 'Threema', 'sure': true, 'sms': false},
    {'package': 'com.android.messages', 'app': 'Messages', 'sure': true, 'sms': true},
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({HaleyChatReply.keyOn: true, HaleyChatReply.keyRead: 'com.discord,ch.threema.app', HaleyChatReply.keyReply: 'com.discord,ch.threema.app', HaleyChatReply.keyTried: 'com.discord,com.whatsapp,ch.threema.app'});
    status = handing = 'OK';
    held = before = null;
    astray = false;
    composing = choosing = 'OK';
    handed = null;
    staged.clear();
    unstaged.clear();
    HaleyMessageRoute.chatForTest = HaleyChatReply();
    composed.clear();
    typed.clear();
    screen = [];
    control = true;
    replies.clear();
    opened.clear();
    smsSent.clear();
    chats = [
      {'key': 'k-sam', 'package': 'com.discord', 'app': 'Discord', 'who': 'Sam Lee', 'text': 'Are you coming tonight?', 'timestamp': 3, 'canReply': true},
      {'key': 'k-ana', 'package': 'com.whatsapp', 'app': 'WhatsApp', 'who': 'Ana', 'text': 'Call me when you can', 'timestamp': 2, 'canReply': true},
      {'key': 'k-bob', 'package': 'com.facebook.orca', 'app': 'Messenger', 'who': 'Bob', 'text': 'lol', 'timestamp': 1, 'canReply': false},
    ];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final a = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'status':
          return {'on': status != 'OFF', 'reader': status != 'NEEDS_READER', 'count': chats.length};
        case 'recent':
          return status == 'OK' ? {'status': 'OK', 'chats': chats} : {'status': status};
        case 'apps':
          return apps;
        case 'prepare':
          if (status != 'OK') return {'status': status};
          if (!chats.any((c) => c['key'] == a['key'])) return {'status': 'GONE'};
          if (astray) return {'status': 'ASTRAY'};
          held = '${a['key']}|${a['text']}';
          return {'status': 'OK', 'approval': 'a${++approvals}', 'before': before ?? (replies.contains(held) ? 'HANDED' : 'NONE')};
        case 'commit':
          if (status != 'OK') return {'status': status};
          final h = held;
          held = null;
          if (h == null || a['approval'] != 'a$approvals') return {'status': 'EXPIRED'};
          if (!chats.any((c) => c['key'] == h.split('|').first)) return {'status': 'GONE'};
          if (handing != 'OK') return {'status': handing};
          replies.add(h);
          handed = DateTime.now();
          return {'status': 'OK'};
        case 'compose':
          composed.add('${a['package']}|${a['text']}|${a['copy']}${a['files'] == null ? '' : '|${(a['files'] as List).join(',')}'}');
          return {'status': a['copy'] == true ? 'OK' : composing};
        case 'type':
          if (!control) return {'status': 'NEEDS_CONTROL'};
          held = '${a['package']}|${a['name']}|${a['text']}';
          return {'status': 'OK', 'approval': 'a${++approvals}', 'before': before ?? 'NONE'};
        case 'typeSend':
          final h = held;
          held = null;
          if (h == null || a['approval'] != 'a$approvals') return {'status': 'EXPIRED'};
          typed.add('$h${a['here'] == true ? '|here' : ''}');
          return screen.isEmpty ? {'status': 'OK'} : screen.removeAt(0);
        case 'typeTakeBack':
          typed.add('take back');
          return {'status': 'GONE'};
        case 'choose':
          return choosing == 'FAILED' ? {'status': 'FAILED'} : {...await _choose(a), 'status': choosing};
        case 'handed':
          return handed == null ? {} : {'package': 'com.discord', 'app': 'Discord', 'at': handed!.millisecondsSinceEpoch};
        case 'stage':
          staged.add(a.containsKey('photo') ? 'photo ${a['photo']}' : '${a['name']}');
          return {'status': 'OK', 'file': 'item-${staged.length}/x'};
        case 'unstage':
          unstaged.addAll((a['files'] as List).cast<String>());
          return {'status': 'OK'};
        case 'repair':
          before = null;
          return {'status': 'OK'};
        case 'cancel':
          held = null;
          return {'status': 'OK'};
        case 'open':
          opened.add(a['key'] as String);
          return {'status': 'OK'};
      }
      return null;
    });
    HaleyMessageRoute.clear();
    HaleyMessageRoute.lastRead = const [];
    HaleyMessageRoute.lastRead = const [];
    HaleyMessageRoute.findForTest = (n) async => n.toLowerCase().startsWith('sam')
        ? const [ContactHit(id: '1', name: 'Sam Lee', phone: '5550103333')]
        : const <ContactHit>[];
    HaleyMessageRoute.namesForTest = () async => ['Sam Lee'];
    HaleyMessageRoute.sendForTest = (to, body) async {
      smsSent.add('$to|$body');
      return true;
    };
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    HaleyMessageRoute.findForTest = null;
    HaleyMessageRoute.namesForTest = null;
    HaleyMessageRoute.sendForTest = null;
    HaleyMessageRoute.chatForTest = null;
    HaleyMessageAttachment.instance.board = null;
    HaleyMessageRoute.clear();
    HaleyMessageRoute.lastRead = const [];
  });

  test('a named chat app reads as a message to that person in that app', () {
    final a = HaleyMessageRoute.read('reply to Sam on Discord saying I will be there at eight')!;
    expect((a.name, a.body, a.app), ('Sam', 'I will be there at eight', 'Discord'));
    final b = HaleyMessageRoute.read('message Ana on WhatsApp that I am outside')!;
    expect((b.name, b.body, b.app, b.whatsapp), ('Ana', 'I am outside', 'WhatsApp', true));
    expect(HaleyMessageRoute.read('text Sam that I am late')!.app, isNull);
    expect(JarvisIntent.fallback('read my WhatsApp messages').type, JarvisIntentType.message);
    expect(JarvisIntent.fallback('reply to Sam on Discord saying ok').type, JarvisIntentType.message);
  });

  test('read-back first; only yes answers through the reply button', () async {
    final a = await HaleyMessageRoute.answer('reply to Sam on Discord saying I will be there at eight');
    expect(a!.spoken, 'To Sam Lee in Discord: "I will be there at eight". Send it?');
    expect(replies, isEmpty);
    final c = await HaleyMessageRoute.answer('change it to on my way');
    expect(c!.spoken, contains('"On my way"'));
    expect(replies, isEmpty);
    final marks = HaleyUndo.instance.marks;
    final y = await HaleyMessageRoute.answer('yes');
    expect(y!.spoken, 'I gave Discord your reply to Sam Lee.');
    expect(HaleyUndo.instance.marks, marks + 1, reason: 'undo says it has gone, and takes back nothing older');
    expect(replies, ['k-sam|On my way']);
    expect(smsSent, isEmpty, reason: 'never falls back to a text message');
  });

  test('no clears it, nothing is sent', () async {
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    final n = await HaleyMessageRoute.answer('no');
    expect(n!.spoken, contains("didn't send"));
    expect(replies, isEmpty);
  });

  group('"that" is what was read last, and only that', () {
    const inbox = MethodChannel('haley/headless_inbox');
    var open = true;
    setUp(() {
      open = true;
      messenger.setMockMethodCallHandler(inbox, (c) async => c.method == 'unlocked' ? open : {
        'status': 'ready', 'source': 'inbox',
        'rows': [{'id': '1', 'sender': '+15550107777', 'body': 'Made up text', 'date': 1}],
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(inbox, null));

    test('a text read after a chat is answered as a text', () async {
      await HaleyHomeReads.answer('read my Discord messages');
      expect(HaleyMessageRoute.lastRead.single.chat, isNotNull);
      status = 'OFF'; // chat apps off: only the text is read
      await HaleyHomeReads.answer('read my last text');
      final one = HaleyMessageRoute.lastRead.single;
      expect((one.from, one.chat), ('+15550107777', null));
    });

    test('texts and chats together: she asks which, and the pick is answered', () async {
      await HaleyHomeReads.answer('read my messages');
      expect(HaleyMessageRoute.lastRead, hasLength(2));
      final asked = await HaleyMessageRoute.answer('reply to that saying yes');
      expect(asked!.spoken, contains('the text from +15550107777'));
      expect(asked.spoken, contains('Sam Lee in Discord'));
      expect(await HaleyNameMatch.instance.reply('the second one'), 'To Sam Lee in Discord: "Yes". Send it?');
      expect(replies, isEmpty);
    });

    test('locked while she was reading: nothing is said of it, and "that" stays what it was', () async {
      open = false;
      expect(await HaleyHomeReads.answer('read my messages'), contains('unlocked'));
      expect(HaleyMessageRoute.lastRead, isEmpty);
    });
  });

  test('reading chats makes "reply to that" answer the newest one', () async {
    final said = HaleyHomeReads.say(await InboxService.instance.messages(app: 'Discord'));
    expect(said, contains('Discord, from Sam Lee: "Are you coming tonight?"'));
    expect(HaleyMessageRoute.lastRead.single.chat?.key, 'k-sam');
    final a = await HaleyMessageRoute.answer('reply to that saying yes, see you');
    expect(a!.spoken, 'To Sam Lee in Discord: "Yes, see you". Send it?');
    await HaleyMessageRoute.answer('send it');
    expect(replies, ['k-sam|Yes, see you']);
  });

  test('asks for the words when none were said', () async {
    final a = await HaleyMessageRoute.answer('reply to Ana on WhatsApp');
    expect(a!.spoken, 'What should the reply to Ana in WhatsApp say?');
    final b = await HaleyMessageRoute.answer('running five minutes late');
    expect(b!.spoken, 'To Ana in WhatsApp: "Running five minutes late". Send it?');
    await HaleyMessageRoute.answer('yes');
    expect(replies, ['k-ana|Running five minutes late']);
  });

  test('no reply button, unknown person, switch off and locked are said plainly', () async {
    final bob = await HaleyMessageRoute.answer('reply to Bob on Messenger saying ok');
    expect(bob!.spoken, contains("don't see Messenger on this phone"));
    final nobody = await HaleyMessageRoute.answer('reply to Zed on Discord saying hi');
    expect(nobody!.spoken, contains('for you to send it?'));
    await HaleyMessageRoute.answer('no');
    status = 'OFF';
    final off = await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    expect(off!.spoken, contains('Turn on "Chat apps"'));
    status = 'LOCKED';
    expect((HaleyHomeReads.say(await InboxService.instance.messages(app: 'Discord'))), 'Unlock your phone first.');
    expect(replies, isEmpty);
  });

  test('the notification went before the yes: nothing sent, said why', () async {
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    chats.clear();
    final y = await HaleyMessageRoute.answer('yes');
    expect(y!.spoken, contains('no longer in your notifications'));
    expect(replies, isEmpty);
  });

  test('two different people equally close is not a match', () async {
    chats.add({'key': 'k-sam2', 'package': 'com.discord', 'app': 'Discord', 'who': 'Sam Carter', 'text': 'yo', 'timestamp': 0, 'canReply': true});
    expect((await HaleyChatReply.instance.find('Sam', app: 'Discord')).chat, isNull);
    expect((await HaleyChatReply.instance.find('Sam Lee', app: 'Discord')).chat?.key, 'k-sam');
    final which = await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    expect(which!.spoken, 'Which one: Sam Lee in Discord or Sam Carter in Discord?');
    final back = await HaleyMessageRoute.answer('Sam Carter');
    expect(back!.spoken, 'To Sam Carter in Discord: "Hi". Send it?');
    await HaleyMessageRoute.answer('yes');
    expect(replies, ['k-sam2|Hi']);
  });

  test('any installed chat app is known by its own name', () async {
    chats.add({'key': 'k-kai', 'package': 'ch.threema.app', 'app': 'Threema', 'who': 'Kai', 'text': 'hey', 'timestamp': 4, 'canReply': true});
    final a = await HaleyMessageRoute.answer('reply to Kai on Threema saying hello');
    expect(a!.spoken, 'To Kai in Threema: "Hello". Send it?');
    expect(HaleyChatReply.appIn('read my Threema messages'), 'Threema');
    expect(HaleyChatReply.appIn('read my messages'), isNull, reason: 'the text message app is not a chat app');
  });

  group('a new message typed and sent on the screen', () {
    setUp(() => HaleyChatReply.instance.setApp('com.discord', hands: true));
    Future<String> say(String said) async => (await HaleyMessageRoute.answer(said))!.spoken;
    const ask = 'message Pat on Discord saying I am outside';

    test('is read back, sent once on the yes, and only in an app that allows it', () async {
      expect(await say(ask), 'New message to Pat in Discord: "I am outside". Send it?');
      expect(await say('change it to I am at the door'), 'New message to Pat in Discord: "I am at the door". Send it?');
      expect(typed, isEmpty);
      expect(await say('yes'), "It's in your chat with Pat in Discord.");
      expect(typed, ['com.discord|Pat|I am at the door']);
      expect(await HaleyMessageRoute.answer('yes'), isNull);
      await say(ask);
      expect(await say('no'), "Okay, I didn't send anything.");
      expect(typed, hasLength(1));
      expect(await say('message Kai on Threema saying hi'), contains('Shall I bring up Threema'));
      expect(composed, isEmpty);
      control = false;
      expect(await say(ask), allOf(contains('screen control'), contains('Shall I bring up Discord')));
    });

    test('a longer name is asked about before anything goes, and kept for next time', () async {
      screen = [{'status': 'PICK', 'names': ['Pat Moss']}];
      await say(ask);
      expect(await say('yes'), 'I found Pat Moss in Discord. Send it to Pat Moss?');
      expect(await say('yes'), "It's in your chat with Pat Moss in Discord.");
      expect(typed, ['com.discord|Pat|I am outside', 'com.discord|Pat Moss|I am outside']);
      expect(await say(ask), 'New message to Pat Moss in Discord: "I am outside". Send it?');
      await say('no');
      screen = [{'status': 'PICK', 'names': ['Lee Ray', 'Lee Hart']}];
      await say('message Lee on Discord saying hi');
      expect(await say('yes'), 'Nothing is sent yet. Did you mean Lee Ray or Lee Hart?');
      expect(await say('the second one'), 'New message to Lee Hart in Discord: "Hi". Send it?');
    });

    test('when she cannot get there the owner opens the chat, and its name is checked', () async {
      screen = [{'status': 'NOT_FOUND'}, {'status': 'OTHER_CHAT', 'names': ['Patch']}];
      await say(ask);
      expect(await say('yes'), "I couldn't find Pat in Discord. Nothing was sent. Open Pat's chat in Discord, then say send it.");
      expect(await say('send it'), 'The chat that is open is Patch. Nothing was sent. Send it to Patch?');
      expect(await say('yes'), "It's in your chat with Patch in Discord.");
      expect(typed, ['com.discord|Pat|I am outside', 'com.discord|Pat|I am outside|here', 'com.discord|Patch|I am outside|here']);
    });

    test('a draft is left alone; after the press nothing is sent again, and a stray message can be taken back', () async {
      screen = [{'status': 'DRAFT'}, {'status': 'UNSEEN'}, {'status': 'STRAYED', 'names': ['Alex']}];
      await say(ask);
      expect(await say('yes'), startsWith('Nothing was sent. Something is already typed'));
      expect(HaleyMessageRoute.waiting, isFalse);
      await say(ask);
      expect(await say('yes'), contains("I can't see it in the chat"));
      expect(HaleyMessageRoute.waiting, isFalse);
      await say(ask);
      expect(await say('yes'), 'That went to Alex, not Pat. Shall I delete it there?');
      expect(await say('yes'), 'I unsent it, and it has gone from your chat with Alex.');
      expect(typed, hasLength(4));
    });
  });

  test('a new message opens the app with the words, and only after a yes; the owner sends it', () async {
    final a = await HaleyMessageRoute.answer('message Pat on Discord saying I am outside');
    expect(a!.spoken, 'For Pat in Discord: "I am outside". Shall I bring up Discord for you to send it?');
    final b = await HaleyMessageRoute.answer('change it to I am at the door');
    expect(b!.spoken, contains('"I am at the door"'));
    expect(composed, isEmpty);
    final y = await HaleyMessageRoute.answer('yes');
    expect(y!.spoken, 'Tap Discord, or Pat if you see them, then press Send.');
    expect(composed, ['com.discord|I am at the door|false']);
    expect(replies, isEmpty);
    await HaleyMessageRoute.answer('message Pat on Discord');
    await HaleyMessageRoute.answer('hello there');
    await HaleyMessageRoute.answer('no');
    expect(composed, hasLength(1));
    // An app that takes no words: copying them is a question of its own.
    composing = 'NO_SHARE';
    await HaleyMessageRoute.answer('message Pat on Discord saying hi');
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, contains('Shall I copy them and open it'));
    expect(composed.last, 'com.discord|Hi|false');
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, contains('I copied your words'));
    expect(composed.last, 'com.discord|Hi|true');
    final gone = await HaleyMessageRoute.answer('message Pat on Viber saying hi');
    expect(gone!.spoken, contains("don't see Viber on this phone"));
  });

  test('the first reply in an app goes as usual, then she asks once where it landed; a no opens chats there instead', () async {
    final p = await SharedPreferences.getInstance();
    await p.remove(HaleyChatReply.keyTried);
    bool wrong() => (p.getString(HaleyChatReply.keyAstray) ?? '').contains('com.discord');
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, contains('did it land in the right chat'));
    expect(replies, hasLength(1));
    await HaleyMessageRoute.answer('yes');
    expect(wrong(), isFalse);
    await HaleyMessageRoute.answer('reply to Sam on Discord saying two');
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, 'I gave Discord your reply to Sam Lee.', reason: 'asked only once');
    await p.remove(HaleyChatReply.keyTried);
    HaleyMessageRoute.chatForTest = HaleyChatReply(); // as after a restart
    await HaleyMessageRoute.answer('reply to Sam on Discord saying three');
    await HaleyMessageRoute.answer('yes');
    expect((await HaleyMessageRoute.answer('no'))!.spoken, contains('From now on I open Discord chats'));
    expect(wrong(), isTrue);
    astray = true;
    expect((await HaleyMessageRoute.answer('reply to Sam on Discord saying four'))!.spoken, contains('Shall I open'));
    await HaleyMessageRoute.answer('yes');
    expect(opened, ['k-sam']);
    expect(replies, hasLength(3));
  });

  test('a chat that changed before the yes is read back again, never sent on the old yes', () async {
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    chats[0] = {...chats[0], 'key': 'k-new'};
    final y = await HaleyMessageRoute.answer('yes');
    expect(y!.spoken, contains('nothing was sent yet. To Sam Lee in Discord: "Hi". Send it?'));
    expect(replies, isEmpty);
    await HaleyMessageRoute.answer('yes');
    expect(replies, ['k-new|Hi']);
  });

  test('no, a second yes and an unknown outcome never send again by themselves', () async {
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    await HaleyMessageRoute.answer('no');
    expect(held, isNull, reason: 'the held words are dropped');
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    handing = 'UNSURE';
    final y = await HaleyMessageRoute.answer('yes');
    expect(y!.spoken, contains("can't tell whether that went"));
    expect(await HaleyMessageRoute.answer('yes'), isNull);
    handing = 'OK';
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    await HaleyMessageRoute.answer('yes');
    final again = await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    expect(again!.spoken, contains('I already gave Discord those words'));
    before = 'UNKNOWN';
    expect((await HaleyMessageRoute.answer('reply to Sam on Discord saying hi'))!.spoken, contains('may already have gone'));
    before = 'UNREADABLE';
    expect((await HaleyMessageRoute.answer('reply to Sam on Discord saying hi'))!.spoken, contains('Shall I start a new note?'));
    final sent = replies.length;
    expect((await HaleyMessageRoute.answer('yes'))!.spoken, contains('"Hi". Send'), reason: 'that yes repairs; the words need their own');
    expect(replies, hasLength(sent));
    expect(replies, ['k-sam|Hi']);
  });

  test('after the first reply, cancel only ends the question; a choice that was not kept is said', () async {
    final p = await SharedPreferences.getInstance();
    String wrong() => p.getString(HaleyChatReply.keyAstray) ?? '';
    Future<void> first(String words) async {
      await p.remove(HaleyChatReply.keyTried);
      HaleyMessageRoute.chatForTest = HaleyChatReply();
      await HaleyMessageRoute.answer('reply to Sam on Discord saying $words');
      expect((await HaleyMessageRoute.answer('yes'))!.spoken, contains('did it land'));
    }
    for (final w in ['cancel', 'never mind', "don't send it", 'stop']) {
      await first('one $w');
      expect((await HaleyMessageRoute.answer(w))!.spoken, 'Okay.');
      expect(wrong(), isEmpty, reason: w);
    }
    await first('two');
    choosing = 'NOW';
    expect((await HaleyMessageRoute.answer('no'))!.spoken, contains('could not save that'));
    await first('three');
    choosing = 'FAILED';
    expect((await HaleyMessageRoute.answer('wrong chat'))!.spoken, contains('would still reply in Discord'));
  });

  test('a reply that went astray can be told at any time, and a text is never laid on a chat app', () async {
    final p = await SharedPreferences.getInstance();
    String wrong() => p.getString(HaleyChatReply.keyAstray) ?? '';
    expect(await HaleyMessageRoute.answer('that went to the wrong chat'), isNull, reason: 'nothing was handed over');
    await HaleyMessageRoute.answer('reply to Sam on Discord saying hi');
    await HaleyMessageRoute.answer('yes');
    HaleyMessageRoute.clockForTest = () => DateTime.now().add(const Duration(hours: 1));
    addTearDown(() => HaleyMessageRoute.clockForTest = null);
    expect(HaleyMessageRoute.wantsMore('That reply went to the wrong person.'), isTrue);
    expect(HaleyMessageRoute.wantsMore('you went the wrong way'), isFalse);
    expect((await HaleyMessageRoute.answer('That reply went to the wrong person.'))!.spoken, contains('From now on I open Discord'));
    expect(wrong(), 'com.discord');
    await HaleyMessageRoute.answer('text Sam that I am late');
    await HaleyMessageRoute.answer('yes');
    expect(await HaleyMessageRoute.answer('that went to the wrong person'), isNull);
    expect((await HaleyMessageRoute.answer('my Threema message went to the wrong account'))!.spoken, contains('open Threema'));
  });

  test('a message about money typed on the screen waits for "Check it is me", like any other', () async {
    const check = MethodChannel('haley/owner_check');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(HaleyOwnerCheck.key, true);
    var answer = 'NO', asks = 0;
    messenger.setMockMethodCallHandler(check, (_) async {
      asks++;
      return answer;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(check, null));
    await _choose({'package': 'com.discord', 'hands': true, 'reply': true});
    Future<String> say(String body) async {
      await HaleyMessageRoute.answer('message Pat on Discord saying $body');
      return (await HaleyMessageRoute.answer('yes'))!.spoken;
    }

    expect(await say('I will pay you 500 dollars'), contains('Nothing was sent'));
    expect(typed, isEmpty);
    expect(asks, 1);
    answer = 'OK';
    await say('I will pay you 500 dollars');
    expect((typed.length, asks), (1, 2));
    await say('see you soon');
    expect((typed.length, asks), (2, 2));
  });

  group('a photo or file', () {
    late HaleyPictureBoard board;
    const files = MethodChannel('haley/files');
    final copied = <String>[];
    setUp(() {
      board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
      HaleyMessageAttachment.instance.board = board;
      copied.clear();
      messenger.setMockMethodCallHandler(files, (call) async {
        copied.add('${call.method} ${call.arguments['path']}');
        return 'item-9/report.pdf';
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(files, null));

    test('only requests to send one to a person are read as that', () {
      AttachmentAsk? of(String s) => HaleyMessageAttachment.read(s);
      final a = of('send this photo to Sam on Discord')!;
      expect((a.what, a.name, a.app, a.texted), ('this photo', 'Sam', 'Discord', false));
      final b = of('Send Sam my last photo on Discord saying look at this')!;
      expect((b.what, b.name, b.app, b.body), ('my last photo', 'Sam', 'Discord', 'look at this'));
      expect(of('text this picture to Sam')!.texted, isTrue);
      expect(of('share report.pdf with Sam on Threema')!.what, 'report.pdf');
      for (final no in ['send these photos to the trash', 'send this photo to the back', 'move this photo to the left', 'send a message to Sam',
            'text Sam that this photo is great', 'send this photo to sam@example.com', 'share report.pdf', 'send report.pdf to my computer']) {
        expect(of(no), isNull, reason: no);
      }
    });

    test('the open photo is copied, read back, and handed over only after the yes', () async {
      final phone = Uint8List.fromList([1, 2, 3]), made = Uint8List.fromList([0x89, 0x50, 3]);
      HaleyPhotoSearch.source[phone] = (id: 42, name: 'IMG_42.jpg', stamp: '1');
      board.add([(bytes: phone, label: 'IMG_42.jpg')]);
      final a = await HaleyMessageRoute.answer('send this photo to Sam on Discord');
      expect(a!.spoken, 'This photo for Sam in Discord. Shall I bring up Discord for you to send it?');
      expect(staged, ['photo 42']);
      expect(composed, isEmpty);
      expect((await HaleyMessageRoute.answer('add look at this'))!.spoken, contains('with "Look at this"'));
      final marks = HaleyUndo.instance.marks;
      expect((await HaleyMessageRoute.answer('yes'))!.spoken, contains('press Send'));
      expect(HaleyUndo.instance.marks, marks + 1);
      expect(composed, ['com.discord|Look at this|false|item-1/x']);
      expect(unstaged, isEmpty, reason: 'the app still has to read it');
      board.add([(bytes: made, label: 'a private prompt')]);
      expect((await HaleyMessageRoute.answer('send picture two to Ana on Discord'))!.spoken, startsWith('Picture 2 for Ana in Discord.'));
      expect(staged.last, 'picture.png', reason: 'what it was made from does not go along');
      await HaleyMessageRoute.answer('no');
      expect(unstaged, ['item-2/x']);
      expect(composed, hasLength(1));
    });

    test('a copy goes when nobody answers in time, with or without another request', () async {
      addTearDown(() => HaleyMessageRoute.clockForTest = null);
      board.add([(bytes: Uint8List.fromList([1]), label: 'x')]);
      var now = DateTime.now();
      HaleyMessageRoute.clockForTest = () => now;
      await HaleyMessageRoute.answer('send this picture to Sam on Discord');
      now = now.add(const Duration(seconds: 91));
      expect(await HaleyMessageRoute.answer('yes'), isNull);
      expect(unstaged, ['item-1/x']);
      fakeAsync((time) {
        HaleyMessageRoute.answer('send this picture to Sam on Discord');
        time.flushMicrotasks();
        expect(staged, hasLength(2));
        time.elapse(const Duration(seconds: 89));
        expect(unstaged, hasLength(1));
        time.elapse(const Duration(seconds: 2));
        expect(unstaged, ['item-1/x', 'item-2/x']);
      });
      expect(composed, isEmpty);
    });

    test('no app named: someone she knows, and she asks which app', () async {
      board.add([(bytes: Uint8List.fromList([1]), label: 'x')]);
      expect((await HaleyMessageRoute.answer('send this picture to Sam'))!.spoken, 'In which app: Discord, Threema or Messages?');
      expect((await HaleyMessageRoute.answer('discord'))!.spoken, contains('for Sam Lee in Discord'));
      await HaleyMessageRoute.answer('yes');
      expect(composed.single, startsWith('com.discord|'));
      expect((await HaleyMessageRoute.answer('text this picture to Sam'))!.spoken, contains('for Sam Lee in Messages'));
    });

    test('a file by name; nothing open and a switched-off app are said plainly', () async {
      HaleyFileActions.instance.lastFile = 'Download/report.pdf';
      expect((await HaleyMessageRoute.answer('send that file to Sam on Discord'))!.spoken, startsWith('Report.pdf for Sam in Discord.'));
      expect(copied, ['stage Download/report.pdf']);
      await HaleyMessageRoute.answer('no');
      expect(unstaged, ['item-9/report.pdf']);
      expect((await HaleyMessageRoute.answer('send this photo to Sam on Discord'))!.spoken, contains('Which photo?'));
      await HaleyChatReply().setApp('com.discord', reply: false);
      expect((await HaleyMessageRoute.answer('send that file to Sam on Discord'))!.spoken, contains('Replying is off'));
      expect(composed, isEmpty);
    });
  });

  test('the skill book finds the chat skill', () {
    expect(HaleySkillBook.match('send this photo to Sam on Messenger')?.id, 'phone.send_files');
    expect(HaleySkillBook.match('read my whatsapp messages')?.id, 'phone.chat_apps');
  });
}
