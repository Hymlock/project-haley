import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Step G acceptance: a test per entry shows its surface and source arriving, and a
// refused yes from each source that may not give one (Telegram remote, tapped suggestion).
// The invocations below are the exact ones the call sites in lib/main.dart and
// lib/screens/home/home_screen.dart make.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late List<HaleyAsk> asks;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HaleyQuestions.instance.clear();
    HaleyNameMatch.instance.clear();
    asks = [];
    HaleyAsk.onTaken = asks.add;
    const voice = MethodChannel('flutter_tts');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(voice, (_) async => 1);
    TaskExecutor.instance.chatTokensForTest = (words) => Stream.value('Mock chat reply');
  });

  tearDown(() {
    HaleyAsk.onTaken = null;
    TaskExecutor.instance.chatTokensForTest = null;
    TaskExecutor.instance.cancel();
    HaleyQuestions.instance.clear();
    HaleyNameMatch.instance.clear();
  });

  test('home Agent and Chat entries arrive as screen/ownerTyped at their stages', () async {
    // Chat (talk stage) runs the fake chat model and nothing else.
    await JarvisService.instance.processCommand('turn on the flashlight',
        origin: JarvisTurnOrigin.ownerTyped,
        surface: AskSurface.screen,
        source: AskSource.ownerTyped,
        stage: AskStage.talk);
    expect(asks.single.surface, AskSurface.screen);
    expect(asks.single.source, AskSource.ownerTyped);

    // Agent (planner stage): the ask is taken with the same naming; execution is the
    // executor's own business and is cancelled at once in the test.
    asks.clear();
    unawaited(JarvisService.instance.processCommand('fixture goal for the planner',
        origin: JarvisTurnOrigin.ownerTyped,
        surface: AskSurface.screen,
        source: AskSource.ownerTyped,
        stage: AskStage.planner));
    await Future<void>.delayed(Duration.zero);
    expect(asks.single.surface, AskSurface.screen);
    expect(asks.single.source, AskSource.ownerTyped);
  });

  test('bubble entries arrive as bubble/ownerTyped (agent start and jarvis command)', () async {
    asks.clear();
    unawaited(JarvisService.instance.processCommand('fixture goal from the bubble',
        surface: AskSurface.bubble,
        source: AskSource.ownerTyped,
        origin: JarvisTurnOrigin.ownerTyped,
        stage: AskStage.planner));
    await Future<void>.delayed(Duration.zero);
    expect(asks.single.surface, AskSurface.bubble);
    expect(asks.single.source, AskSource.ownerTyped);

    asks.clear();
    await JarvisService.instance
        .processCommand('what time is it',
            surface: AskSurface.bubble, source: AskSource.ownerTyped, origin: JarvisTurnOrigin.ownerTyped)
        .timeout(const Duration(seconds: 5), onTimeout: () {});
    expect(asks.first.surface, AskSurface.bubble);
    expect(asks.first.source, AskSource.ownerTyped);
  });

  test('Telegram and Studio entries carry their true surface and source', () async {
    asks.clear();
    unawaited(JarvisService.instance.processCommand('fixture goal from telegram',
        surface: AskSurface.telegram,
        source: AskSource.ownerRemote,
        origin: JarvisTurnOrigin.external,
        stage: AskStage.planner,
        telegramChatId: 'fixture-chat'));
    await Future<void>.delayed(Duration.zero);
    expect(asks.single.surface, AskSurface.telegram);
    expect(asks.single.source, AskSource.ownerRemote);

    // Studio's existing call: processCommand(command, surface: studio, source: ownerTap).
    asks.clear();
    await JarvisService.instance
        .processCommand('what time is it', surface: AskSurface.studio, source: AskSource.ownerTap)
        .timeout(const Duration(seconds: 5), onTimeout: () {});
    expect(asks.first.surface, AskSurface.studio);
    expect(asks.first.source, AskSource.ownerTap);
  });

  test('caller-level acknowledgement: a refused Telegram start is reported, never a false start', () async {
    HaleyQuestions.instance.ask('fixture', 'Send the synthetic message?',
        waiting: () => true, drop: () {}, verbs: const {'send'});
    final refused = <String>[];
    // The exact shape lib/main.dart now uses: refusal is decided synchronously at
    // submission, so the caller can say "Not started" instead of "Starting".
    var saidStarting = false;
    final started = JarvisService.instance.processCommand('yes',
        surface: AskSurface.telegram,
        source: AskSource.ownerRemote,
        origin: JarvisTurnOrigin.external,
        stage: AskStage.planner,
        telegramChatId: 'fixture-chat',
        onRefused: refused.add);
    if (refused.isEmpty) saidStarting = true;
    unawaited(started);
    expect(refused, ['Haley is waiting for an answer on the phone.']);
    expect(saidStarting, isFalse);
    expect(asks, isEmpty);
  });

  test('a refused yes: Telegram remote and tapped suggestion leave the question waiting', () async {
    var drops = 0;
    HaleyQuestions.instance.ask('fixture', 'Send the synthetic message?',
        waiting: () => true, drop: () => drops++, verbs: const {'send'});
    final before = HaleyQuestions.instance.current!.id;

    await JarvisService.instance.processCommand('yes',
        surface: AskSurface.telegram,
        source: AskSource.ownerRemote,
        origin: JarvisTurnOrigin.external,
        stage: AskStage.planner,
        telegramChatId: 'fixture-chat');
    await JarvisService.instance.processCommand('yes',
        surface: AskSurface.suggestion, source: AskSource.ownerTap, origin: JarvisTurnOrigin.ownerTyped);

    expect(HaleyQuestions.instance.current?.id, before, reason: 'the question is still waiting for the owner');
    expect(drops, 0);
    expect(asks, isEmpty, reason: 'a refused yes is never taken as a new request called yes');
  });
}
