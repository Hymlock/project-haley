import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_online_context.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Phone run, Dec 19: "how tall can they get" after a giraffe fact reached Grok without the
// giraffes. Owner, Dec 16: memory goes to the online model after one yes, then automatically.
AiService get ai => AiService.instance;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sent = <List<Map<String, dynamic>>>[];
  const history = [
    {'role': 'user', 'content': 'tell me one short fact about giraffes'},
    {'role': 'assistant', 'content': 'Giraffes have the same number of neck bones as people.'},
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.init();
    await SettingsService.instance.setOnlineAllowed(true);
    await SettingsService.instance.setOnlineSeesConversation(null);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    ai.chatModelForTest = () async => 'online';
    ai.onlineForTest = (m) async {
      sent.add(m);
      return 'Up to about five and a half metres.';
    };
    sent.clear();
    HaleyQuestions.instance.clear();
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    ai.onlineForTest = null;
  });

  test('the first follow-up asks once; the yes answers it with the earlier turns', () async {
    final ask = await ai.chat(message: 'how tall can they get', history: history, inFull: true);
    expect(ask, HaleyOnlineContext.question);
    expect(sent, isEmpty, reason: 'nothing goes online before the yes');
    expect(HaleyOnlineContext.instance.wants('yes'), isTrue);
    expect(await HaleyOnlineContext.instance.answer('yes'), 'Up to about five and a half metres.');
    expect(SettingsService.instance.onlineSeesConversation, isTrue);
    expect(sent.single.map((m) => m['content']).join('\n'), contains('giraffes'));
    // From now on, automatic.
    expect(await ai.chat(message: 'where do they live', history: history, inFull: true), 'Up to about five and a half metres.');
    expect(sent, hasLength(2));
    expect(sent.last.map((m) => m['content']).join('\n'), contains('giraffes'));
  });

  test('a no keeps earlier turns on the phone and asks no more', () async {
    await ai.chat(message: 'how tall can they get', history: history, inFull: true);
    expect(await HaleyOnlineContext.instance.answer('no'), contains('stay on the phone'));
    expect(SettingsService.instance.onlineSeesConversation, isFalse);
    expect(HaleyOnlineContext.instance.wants('yes'), isFalse);
  });

  test('after a no, a standalone question with a pronoun still goes online', () async {
    await SettingsService.instance.setOnlineSeesConversation(false);
    expect(await ai.chat(message: 'how hot is it on Venus', history: history, inFull: true), 'Up to about five and a half metres.');
    expect(sent.single.map((m) => m['content']).join('\n'), isNot(contains('giraffes')));
  });

  test('turned off while a shared question is on its way: its answer is dropped', () async {
    await SettingsService.instance.setOnlineSeesConversation(true);
    ai.onlineForTest = (m) async {
      sent.add(m);
      await SettingsService.instance.setOnlineSeesConversation(false);
      await SettingsService.instance.setOnlineSeesConversation(true); // off and on again: still dropped
      return 'A late answer.';
    };
    final reply = await ai.onlineChat('how tall can they get', history);
    expect(reply, isNot('A late answer.'));
  });

  test('a new question needs no earlier turns and asks nothing', () async {
    expect(await ai.chat(message: 'what is a quasar', history: history, inFull: true), isNot(HaleyOnlineContext.question));
    expect(sent.single.map((m) => m['content']).join('\n'), isNot(contains('giraffes')));
  });

  test('switched on and off by voice, and only the last few turns are sent', () async {
    expect(await HaleyOnlineContext.instance.answer('Share our conversation with the online model.'), startsWith('Done.'));
    expect(SettingsService.instance.onlineSeesConversation, isTrue);
    final long = [for (var i = 0; i < 20; i++) {'role': i.isEven ? 'user' : 'assistant', 'content': 'turn $i'}];
    expect(HaleyOnlineContext.recent(long), hasLength(HaleyOnlineContext.turns));
    expect(await HaleyOnlineContext.instance.answer('stop sharing our conversation with the online model'), startsWith('Done.'));
    expect(SettingsService.instance.onlineSeesConversation, isFalse);
    final mixed = [
      {'role': 'user', 'content': 'add my prescription refill to my to-do list'},
      {'role': 'assistant', 'content': 'Added prescription refill.'},
      ...history,
    ];
    expect(HaleyOnlineContext.recent(mixed).map((m) => m['content']).join(' '), isNot(contains('prescription')));
    expect(HaleyOnlineContext.recent(mixed), hasLength(2));
    expect(HaleySkillBook.match('share our conversation with the online model')?.id, 'online.context');
  });
}
