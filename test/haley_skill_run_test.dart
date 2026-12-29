import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_ops.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_skill_router.dart';
import 'package:private_agent/services/haley_skill_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A skill picked by the router is run by its id (W3 step C).
void main() {
  final ran = <String>[];
  OpAnswerer one(String op, {bool takes = true, String? says = 'Here.'}) =>
      (op: op, wants: (_) => takes, answer: (t) async {
        ran.add('$op: $t');
        return says == null ? null : HaleyTurnResult(says, result: const {'outcome': 'done', 'launch': 'x'});
      });
  HaleySkill skill(String id) => HaleySkillBook.all.firstWhere((s) => s.id == id);
  setUp(ran.clear);

  test('only its own operation reads the words, whoever stands before it', () async {
    final out = await runSkillById(skill('media.photo_search'), 'find photos of my dog', [one('files'), one('photo_search')]);
    expect(ran, ['photo_search: find photos of my dog']);
    expect((out.op, out.state, out.spoken), ('photo_search', TurnState.done, 'Here.'));
    expect(out.asResult, {'launch': 'x', 'outcome': 'done'});
  });

  test('what changes, sends or deletes is not run this way yet, and nothing is started', () async {
    for (final (id, words) in [
      ('phone.messages', 'tell Brenda I am late'),
      ('plan.timer', 'set a timer for ten minutes'),
      ('file.library', 'delete the songs you made'),
    ]) {
      final all = [for (final o in HaleyOps.all) one(o.id)];
      expect((await runSkillById(skill(id), words, all)).mayTryNext, isTrue, reason: id);
    }
    expect(ran, isEmpty);
  });

  test('a skill that only looks does not reach code that changes something through its words', () async {
    final all = [for (final o in HaleyOps.all) one(o.id)];
    for (final (id, words) in [
      ('files.list', 'rename report.pdf to budget.pdf'),
      ('files.list', 'move report.pdf to Documents'),
      ('files.search', 'delete report.pdf'),
      ('files.open', 'share report.pdf'),
      ('file.output_history', 'delete the last picture you made'),
      ('media.photo_search', 'look through my photos'),
      ('phone.status', 'set the volume to ten'),
      ('memory.recall', 'forget my birthday'),
      ('phone.maps', 'turn on do not disturb'),
      ('media.list', 'rename my last song to Highway'),
    ]) {
      expect((await runSkillById(skill(id), words, all)).mayTryNext, isTrue, reason: '$id: $words');
    }
    expect(ran, isEmpty);
    // The same operations still look when that is what the words say.
    expect((await runSkillById(skill('files.list'), 'list my downloads', all)).op, 'files');
    expect((await runSkillById(skill('file.output_history'), 'list the pictures you made', all)).op, 'output_history');
  });

  test('words its operation does not take go on as before', () async {
    expect((await runSkillById(skill('media.photo_search'), 'hm', [one('photo_search', takes: false)])).mayTryNext, isTrue);
    expect((await runSkillById(skill('media.photo_search'), 'hm', [one('photo_search', says: null)])).mayTryNext, isTrue);
    expect((await runSkillById(skill('media.photo_search'), 'hm', [one('files')])).mayTryNext, isTrue);
  });

  test('what a tool has now is not a question about the world, and the other way round', () {
    bool now(String said) => JarvisService.asksForNow(said, JarvisIntent.fallback(said).type);
    for (final said in ["what's the weather", "what's on my shopping list", "what's the news", "what's my next appointment", "what's the score of the game", 'what is the price of bitcoin']) {
      expect(now(said), isTrue, reason: said);
    }
    for (final said in ['how does weather work', 'what is bitcoin', 'what is the stock market', 'what are the rules of cricket', 'how to schedule a meeting politely', 'what is a calendar year']) {
      expect(now(said), isFalse, reason: said);
    }
  });

  group('her own screen', () {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    late JarvisService jarvis;
    var asked = 0;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (_) async => true);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (_) async => 1);
      jarvis = JarvisService.instance;
      HaleyRuns.instance.resetForTest();
      HaleyRuns.jobs = () async => null;
      asked = 0;
      HaleySkillRouter.rankForTest = (q, keys, lines) async => [for (final k in keys) k == 'skill:media.photo_search' && q.contains('dog') ? 0.6 : 0.0];
      HaleyIntercepts.instance = HaleyIntercepts(
        models: HaleyModelManager(memory: () async => const MemoryInfo(availableBytes: 8 << 30, lowMemory: false)),
        workflows: LearnedWorkflows(approvedNames: () => const []),
        pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (o, t, p) async => ''),
        runWorkflow: (_) async => '',
        extra: [
          (wants: (t) => t.startsWith('find photos of'), answerer: TurnAnswerer('photo_search', (t) async {
            ran.add(t);
            return const HaleyTurnResult('Here are 4 photos.');
          })),
        ],
      );
    });
    tearDown(() {
      HaleySkillRouter.rankForTest = null;
      HaleyHeadlessTurn.restateForTest = null;
      HaleyIntercepts.instance = null;
      HaleyNameMatch.instance.clear();
      HaleyRuns.instance.resetForTest();
      debugDefaultTargetPlatformOverride = null;
    });
    Future<void> says(String words) => jarvis.processCommand(words, origin: JarvisTurnOrigin.ownerTyped).timeout(const Duration(seconds: 8), onTimeout: () {});

    test('words no rule takes reach the skill the router picks, by its id', () async {
      HaleyHeadlessTurn.restateForTest = (s, p) async {
        asked++;
        return 'SKILL: media.photo_search\nREQUEST: find photos of my dog';
      };
      await says('got any of the dog lying around on here');
      expect(ran, ['find photos of my dog']);
      expect(jarvis.lastJarvisSpeech, 'Here are 4 photos.');
    });

    test('a routed private photo result is absent from the next online request', () async {
      const privateResult = 'Here are 4 photos.';
      final ai = AiService.instance;
      final settings = SettingsService.instance;
      await settings.init();
      final before = settings.onlineAllowed;
      final oldModel = ai.chatModelForTest;
      final oldProvider = ai.onlineForTest;
      addTearDown(() async {
        ai.chatModelForTest = oldModel;
        ai.onlineForTest = oldProvider;
        await settings.setOnlineAllowed(before);
      });
      await settings.setOnlineAllowed(true);
      ai.chatModelForTest = () async => 'online';
      final provider = <List<Map<String, dynamic>>>[];
      ai.onlineForTest = (messages) async {
        provider.add(messages);
        return 'I hear you.';
      };
      HaleyHeadlessTurn.restateForTest = (_, _) async => 'SKILL: media.photo_search\nREQUEST: find photos of my dog';
      await says('got any of the dog lying around on here');
      expect(ran, ['find photos of my dog']);
      expect(jarvis.lastJarvisSpeech, privateResult);
      expect(provider, isEmpty);
      await says('I feel lonely tonight');
      expect(provider, hasLength(1));
      expect(provider.single.toString(), isNot(contains(privateResult)));
      expect(provider.single.toString(), isNot(contains('got any of the dog')));
    });

    test('guided online full replies keep the longer timeout, short replies do not', () async {
      final ai = AiService.instance;
      final settings = SettingsService.instance;
      await settings.init();
      final before = settings.onlineAllowed;
      final oldModel = ai.chatModelForTest;
      final oldProvider = ai.onlineForTest;
      addTearDown(() async {
        ai.chatModelForTest = oldModel;
        ai.onlineForTest = oldProvider;
        await settings.setOnlineAllowed(before);
      });
      await settings.setOnlineAllowed(true);
      ai.chatModelForTest = () async => 'online';
      ai.onlineForTest = (_) async => 'Here is the answer.';
      Future<List<Duration>> budget(bool full) async {
        final timers = <Duration>[];
        await runZoned(() => ai.onlineChat('Tell me a story.', [], length: 'Extra guidance.',
          full: full), zoneSpecification: ZoneSpecification(createTimer: (self, parent, zone, delay, fn) {
            timers.add(delay);
            return parent.createTimer(zone, delay, fn);
          }));
        return timers;
      }
      expect(await budget(true), contains(const Duration(seconds: 45)));
      expect(await budget(false), contains(const Duration(seconds: 25)));
    });

    test('plain talk does not ask the router, and a skill that changes things is not run from here', () async {
      HaleyHeadlessTurn.restateForTest = (s, p) async {
        asked++;
        return 'SKILL: file.delete\nREQUEST: find photos of my dog';
      };
      await says('I feel lonely tonight');
      expect(asked, 0);
      await says('got any of the dog lying around on here');
      expect(asked, 1);
      expect(ran, isEmpty);
    });

    test('no model to choose: an order gets buttons, and the pick is hers to answer', () async {
      HaleyHeadlessTurn.restateForTest = (s, p) async => throw TimeoutException('slow');
      final p = await pickSkill('some image of a cow maybe', ask: HaleyHeadlessTurn.restateForTest);
      expect(p!.noModel, isTrue);
      askWhichSkill('some image of a cow maybe', p, HaleyIntercepts.instance!.byId, notOn: OpPlace.cardOnly);
      expect(HaleyNameMatch.instance.choices.first, 'Make a picture');
      await says('Make a picture');
      expect(jarvis.lastJarvisSpeech, contains('ask me like this'));
      expect(ran, isEmpty);
    });

    test('stop said while the model is still choosing: nothing is run and nothing is asked', () async {
      final slow = Completer<String>();
      HaleyHeadlessTurn.restateForTest = (s, p) {
        asked++;
        return slow.future;
      };
      final turn = says('got any of the dog lying around on here');
      while (asked == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      unawaited(says('stop'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      slow.complete('SKILL: media.photo_search\nREQUEST: find photos of my dog');
      await turn;
      expect(ran, isEmpty);
      expect(HaleyNameMatch.instance.waiting, isFalse);
    });

    test('the buttons are for the next request only: a later yes or no is never theirs', () async {
      HaleyHeadlessTurn.restateForTest = (s, p) async => throw TimeoutException('slow');
      const words = 'some image of a cow maybe';
      Future<void> ask() async {
        final p = await pickSkill(words, ask: HaleyHeadlessTurn.restateForTest);
        askWhichSkill(words, p!, HaleyIntercepts.instance!.byId, notOn: OpPlace.cardOnly);
      }
      await ask();
      HaleyNameMatch.instance.newRequest();
      expect(HaleyNameMatch.instance.waiting, isTrue);
      HaleyNameMatch.instance.newRequest();
      expect(HaleyNameMatch.instance.waiting, isFalse);
      expect(HaleyNameMatch.instance.choices, isEmpty);
      expect(await HaleyNameMatch.instance.reply('no'), isNull);
    });

    test('a request taken before the buttons were shown does not answer them', () async {
      HaleyHeadlessTurn.restateForTest = (s, p) async => throw TimeoutException('slow');
      const words = 'some image of a cow maybe';
      final p = await pickSkill(words, ask: HaleyHeadlessTurn.restateForTest);
      HaleyAsk asked(String w) => HaleyAsk(w, surface: AskSurface.screen, source: AskSource.ownerTyped);
      final go = Completer<void>();
      // Said while the first was still being worked out, and looked at after its question came.
      final queued = asked('Make a picture').take(() async {
        await go.future;
        return HaleyNameMatch.instance.reply('Make a picture');
      });
      askWhichSkill(words, p!, HaleyIntercepts.instance!.byId, notOn: OpPlace.cardOnly);
      go.complete();
      expect(await queued, isNull);
      expect(HaleyNameMatch.instance.waiting, isTrue, reason: 'still there for the next one');
      final shown = HaleyNameMatch.instance.questionId;
      expect(shown, isNotNull);
      expect(await asked('Make a picture').take(() => HaleyNameMatch.instance.reply('Make a picture')), contains('ask me like this'));
      expect(HaleyNameMatch.instance.questionId, isNull, reason: 'its buttons are over with it');
      askWhichSkill(words, p, HaleyIntercepts.instance!.byId, notOn: OpPlace.cardOnly);
      expect(HaleyNameMatch.instance.questionId, isNot(shown));
    });

    test('words that stay on the phone as talk are not sent online to be routed', () async {
      SharedPreferences.setMockInitialValues({'haley_online_allowed': true});
      final sent = <Object>[];
      AiService.instance.onlineForTest = (m) async {
        sent.add(m);
        return 'SKILL: chat';
      };
      addTearDown(() => AiService.instance.onlineForTest = null);
      await AiService.instance.plainRoute(system: 's', message: 'made-up private words', mayOnline: false, phone: () async => false);
      expect(sent, isEmpty);
    });
  });
}
