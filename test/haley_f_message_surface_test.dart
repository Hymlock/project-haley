import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/system_control_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const tts = MethodChannel('flutter_tts');
  const voice = MethodChannel('com.local.haley/local_voice');
  const chat = MethodChannel('com.local.haley/embedded_chat');

  for (final card in [false, true]) {
    final surface = card ? 'wake card' : 'screen';
    test('SMS read-back belongs to its owner: $surface', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      SharedPreferences.setMockInitialValues({});
      await HaleyApprovals.instance.refresh();
      HaleyHeadlessTurn.cardUnlocked = true;
      HaleyQuestions.instance.clear();
      HaleyMessageRoute.clear();
      final writes = <(String, String)>[];
      HaleyMessageRoute.findForTest = (_) async => const [
        ContactHit(id: 'fixture', name: 'Test Person', phone: '+15550101234'),
      ];
      HaleyMessageRoute.sendForTest = (to, text) async {
        writes.add((to, text));
        return true;
      };
      final messenger = binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(tts, (_) async => 1);
      messenger.setMockMethodCallHandler(voice, (_) async => true);
      messenger.setMockMethodCallHandler(chat, (_) async => null);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        HaleyHeadlessTurn.cardUnlocked = false;
        HaleyQuestions.instance.clear();
        HaleyMessageRoute.clear();
        HaleyMessageRoute.findForTest = null;
        HaleyMessageRoute.sendForTest = null;
        messenger.setMockMethodCallHandler(tts, null);
        messenger.setMockMethodCallHandler(voice, null);
        messenger.setMockMethodCallHandler(chat, null);
      });
      final home = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
      Future<void> ask(String words) async {
        if (card) {
          await home.run(words);
        } else {
          await JarvisService.instance.processCommand(words, origin: JarvisTurnOrigin.ownerTyped);
        }
      }

      final before = DateTime.now().subtract(const Duration(seconds: 5));
      final origin = card ? HaleyOpenTurn.card : HaleyOpenTurn.screen;
      await HaleyOpenTurn.write(request: 'weather', reply: 'Old weather fixture.',
          by: origin, at: before, asked: before);
      await ask('text Test Person saying synthetic declined');
      expect(HaleyMessageRoute.waiting, isTrue);
      expect(writes, isEmpty);
      await HaleyOpenTurn.replied('Late weather fixture.', asked: before, by: origin);
      expect(await HaleyOpenTurn.read(), isNull);
      expect(await HaleyOpenTurn.lastReply(by: origin, own: 'Old weather fixture.'), isEmpty);
      var rewrites = 0;
      expect(await HaleyOpenTurn.resolve('and tomorrow?', by: origin, ask: (_) async {
        rewrites++;
        return 'Old forecast';
      }), 'and tomorrow?');
      expect(rewrites, 0);
      final other = card ? HaleyOpenTurn.screen : HaleyOpenTurn.card;
      expect(await HaleyOpenTurn.lastReply(by: other, own: 'Older public fixture'), isEmpty);
      await ask('no');
      expect(writes, isEmpty);
      expect(HaleyMessageRoute.waiting, isFalse);

      await ask('text Test Person saying synthetic accepted');
      expect(HaleyMessageRoute.waiting, isTrue);
      expect(writes, isEmpty);
      await ask('yes');
      expect(writes, [('+15550101234', 'Synthetic accepted')]);
      expect(HaleyMessageRoute.waiting, isFalse);
      final continuity = await HaleyOpenTurn.read();
      expect(continuity?.reply ?? '', isNot(contains('Test Person')));
      expect(continuity?.request ?? '', isNot(contains('Test Person')));
      if (!card) expect(JarvisService.instance.lastReplyPrivate, isTrue);

      await ask('text Test Person saying synthetic replaced');
      expect(HaleyMessageRoute.waiting, isTrue);
      HaleyQuestions.instance.ask('fixture-replacement', 'Do a different mock action?',
          waiting: () => true, drop: () {});
      expect(HaleyMessageRoute.waiting, isFalse);
      await ask('yes');
      expect(writes, [('+15550101234', 'Synthetic accepted')]);
      HaleyQuestions.instance.clear();

      await ask('text Test Person saying synthetic locked');
      expect(HaleyMessageRoute.waiting, isTrue);
      if (card) {
        HaleyHeadlessTurn.cardUnlocked = false;
        await ask('yes');
      } else {
        await runZoned(() => ask('yes'),
            zoneValues: {HaleyExperience.lockedZoneKey: true});
      }
      expect(writes, [('+15550101234', 'Synthetic accepted')]);

      HaleyHeadlessTurn.cardUnlocked = true;
      HaleyQuestions.instance.clear();
      await ask('text Test Person saying synthetic remembered');
      expect(HaleyMessageRoute.waiting, isTrue);
      await ask("yes, don't ask again");
      expect(writes, [
        ('+15550101234', 'Synthetic accepted'),
        ('+15550101234', 'Synthetic remembered'),
      ]);
      await HaleyApprovals.instance.refresh();
      expect(HaleyApprovals.instance.isAlways('send.text'), isTrue);
    });
  }
  test('a detached message answer cannot spend the owner read-back', () async {
    SharedPreferences.setMockInitialValues({});
    await HaleyApprovals.instance.refresh();
    HaleyMessageRoute.clear();
    HaleyQuestions.instance.clear();
    var sent = 0;
    HaleyMessageRoute.findForTest = (_) async => const [
      ContactHit(id: 'fixture', name: 'Test Person', phone: '+15550101234'),
    ];
    HaleyMessageRoute.sendForTest = (_, _) async { sent++; return true; };
    addTearDown(() {
      HaleyQuestions.instance.clear();
      HaleyMessageRoute.clear();
      HaleyMessageRoute.findForTest = null;
      HaleyMessageRoute.sendForTest = null;
    });
    await answerSharedMessageTurn('text Test Person saying the synthetic reply');
    expect(HaleyMessageRoute.waiting, isTrue);
    for (final source in [AskSource.ownerRemote, AskSource.external, AskSource.proactive]) {
      final ask = HaleyAsk('yes', surface: AskSurface.telegram, source: source);
      expect((await ask.take(() => answerSharedMessageTurn('yes')))?.spoken, contains('directly'));
      expect(HaleyMessageRoute.waiting, isTrue);
      expect(sent, 0);
    }
    expect((await answerSharedMessageTurn('yes'))?.spoken, 'Sent to Test Person.');
    expect(sent, 1);
  });

  test('typed and wake email open the same private draft without sending', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    HaleyQuestions.instance.clear();
    HaleyHeadlessTurn.cardUnlocked = true;
    final messenger = binding.defaultBinaryMessenger;
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    final launched = <String>[];
    messenger.setMockMethodCallHandler(tts, (_) async => 1);
    messenger.setMockMethodCallHandler(voice, (_) async => true);
    messenger.setMockMethodCallHandler(launcher, (call) async {
      expect(call.method, 'launch');
      launched.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      HaleyHeadlessTurn.cardUnlocked = false;
      HaleyQuestions.instance.clear();
      messenger.setMockMethodCallHandler(tts, null);
      messenger.setMockMethodCallHandler(voice, null);
      messenger.setMockMethodCallHandler(launcher, null);
    });
    final card = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    const words = 'draft an email to test@example.test with subject test saying synthetic body';
    final output = await card.run(words);
    expect(output['privateRead'], true);
    final uri = Uri.parse(output['launch'] as String);
    expect(uri.scheme, 'mailto');
    expect(uri.path, 'test@example.test');
    expect(uri.queryParameters['body'], 'Synthetic body');
    expect(launched, isEmpty);
    await JarvisService.instance.processCommand(words, origin: JarvisTurnOrigin.ownerTyped);
    expect(launched, [uri.toString()]);
    expect(JarvisService.instance.lastReplyPrivate, isTrue);
    expect(await HaleyOpenTurn.read(), isNull);
    await runZoned(() => JarvisService.instance.processCommand(words, origin: JarvisTurnOrigin.ownerTyped),
        zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect(launched, [uri.toString()]);
  });

  test('the foreground delivery opens a shared draft exactly once', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    HaleyMessageRoute.clear();
    HaleyQuestions.instance.clear();
    final messenger = binding.defaultBinaryMessenger;
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    const words = 'open the synthetic review draft';
    const uri = 'sms:+15550101234?body=Synthetic%20draft';
    final shown = <String>[];
    messenger.setMockMethodCallHandler(tts, (_) async => 1);
    messenger.setMockMethodCallHandler(voice, (_) async => true);
    messenger.setMockMethodCallHandler(launcher, (call) async {
      expect(call.method, 'launch');
      shown.add(call.arguments['url'] as String);
      return true;
    });
    final baseline = HaleyIntercepts.instance;
    HaleyIntercepts.instance = HaleyIntercepts(
      models: HaleyModelManager(memory: () async =>
          const MemoryInfo(availableBytes: 8 << 30, lowMemory: false)),
      workflows: LearnedWorkflows(approvedNames: () => const []),
      pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (_, _, _) async => ''),
      runWorkflow: (_) async => '',
      extra: [(wants: (said) => said == words,
        answerer: TurnAnswerer('message_files', (_) async =>
          const HaleyTurnResult('Review the draft. Nothing was sent.', result: {
            'privateRead': true, 'messageLaunch': uri,
          })))],
    );
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(tts, null);
      messenger.setMockMethodCallHandler(voice, null);
      messenger.setMockMethodCallHandler(launcher, null);
      HaleyIntercepts.instance = baseline;
    });
    await JarvisService.instance.processCommand(words, origin: JarvisTurnOrigin.ownerTyped);
    expect(shown, [uri]);
  });

}
