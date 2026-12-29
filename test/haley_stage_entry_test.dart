import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('Chat starts at the model even when the request sounds like a tool', () async {
    SharedPreferences.setMockInitialValues({});
    final tts = binding.defaultBinaryMessenger;
    const voice = MethodChannel('flutter_tts');
    tts.setMockMethodCallHandler(voice, (_) async => 1);
    final asks = <HaleyAsk>[];
    final chatInputs = <String>[];
    HaleyAsk.onTaken = asks.add;
    TaskExecutor.instance.chatTokensForTest = (words) {
      chatInputs.add(words);
      return Stream.value('Mock chat reply');
    };
    addTearDown(() {
      HaleyAsk.onTaken = null;
      TaskExecutor.instance.chatTokensForTest = null;
      tts.setMockMethodCallHandler(voice, null);
    });
    await JarvisService.instance.processCommand('turn on the flashlight',
        stage: AskStage.talk, origin: JarvisTurnOrigin.ownerTyped);
    expect(chatInputs, ['turn on the flashlight']);
    expect(asks.single.surface, AskSurface.screen);
    expect(asks.single.source, AskSource.ownerTyped);
  });
  test('Chat does not send an explicit memory question to the model after a lock', () async {
    SharedPreferences.setMockInitialValues({});
    final hub = HaleyMemory.instance;
    final oldScorer = hub.scorer;
    final store = FakeMemoryBackend();
    hub.useForTest(() => OwnerMemory.openBackend(store));
    var locked = false;
    hub.scorer = _LockDuringRead(() => locked = true);
    final modelInputs = <String>[];
    TaskExecutor.instance.chatTokensForTest = (words) {
      modelInputs.add(words);
      return Stream.value('Unexpected model call');
    };
    addTearDown(() {
      hub.scorer = oldScorer;
      TaskExecutor.instance.chatTokensForTest = null;
    });
    await runZoned(() => JarvisService.instance.processCommand('what is my locker',
        stage: AskStage.talk, origin: JarvisTurnOrigin.ownerTyped),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    expect(locked, isTrue, reason: 'lock happened during the read, not before the request');
    expect(modelInputs, isEmpty);
  });

  test('remote and suggestion replies leave the local question and its options intact', () async {
    SharedPreferences.setMockInitialValues({});
    final questions = HaleyQuestions.instance;
    questions.clear();
    final names = HaleyNameMatch.instance;
    names.clear();
    addTearDown(() { questions.clear(); names.clear(); HaleyAsk.onTaken = null; });
    var drops = 0;
    questions.ask('fixture', 'Send the synthetic message?',
        waiting: () => true, drop: () => drops++, verbs: const {'send'});
    final initial = questions.current!.id;
    final seen = <HaleyAsk>[];
    final refused = <String>[];
    HaleyAsk.onTaken = seen.add;
    await JarvisService.instance.processCommand('yes', stage: AskStage.planner,
        origin: JarvisTurnOrigin.external, surface: AskSurface.telegram,
        source: AskSource.ownerRemote, telegramChatId: 'fixture', onRefused: refused.add);
    await JarvisService.instance.processCommand('no', origin: JarvisTurnOrigin.ownerTyped,
        surface: AskSurface.suggestion, source: AskSource.ownerTap);
    expect(refused, ['Haley is waiting for an answer on the phone.']);
    expect(questions.current?.id, initial);
    expect(seen, isEmpty);
    expect(drops, 0);
    questions.clear();
    var picks = 0;
    names.ask('fixture', 'which one', ['First draft', 'Second draft'], (_) async {
      picks++;
      return 'Picked';
    }, keep: false);
    final question = names.questionId;
    expect(question, isNotNull);
    await JarvisService.instance.processCommand('Second draft',
        origin: JarvisTurnOrigin.ownerTyped, surface: AskSurface.suggestion,
        source: AskSource.ownerTap);
    expect(names.questionId, question);
    expect(names.choices, ['First draft', 'Second draft']);
    expect(seen, isEmpty);
    expect(picks, 0);
  });
  test('a queue button answers the run it belongs to, not an older question', () async {
    SharedPreferences.setMockInitialValues({});
    final runs = HaleyRuns.instance;
    runs.resetForTest();
    addTearDown(runs.resetForTest);
    // Initialize the normal screen delivery; it must not install a global tap reroute.
    await JarvisService.instance.processCommand('what time is it',
        origin: JarvisTurnOrigin.ownerTyped);
    final older = HaleyRun(71, 'older', ['older step']);
    final chosen = HaleyRun(72, 'chosen', ['chosen step']);
    runs.runs.addAll([older, chosen]);
    var olderAnswered = false;
    final old = runs.ask(older, older.steps.single, 'older question', ['Yes', 'No'])
        .then((value) { olderAnswered = true; return value; });
    final answer = runs.ask(chosen, chosen.steps.single, 'chosen question', ['Yes', 'No']);
    final questions = HaleyQuestions.instance;
    var dropCount = 0;
    questions.ask('fixture-free', 'What should the mock text say?',
        waiting: () => true, drop: () => dropCount++, free: true);
    await JarvisService.instance.processCommand('what time is it', origin: JarvisTurnOrigin.ownerTyped,
        surface: AskSurface.suggestion, source: AskSource.ownerTap);
    expect(dropCount, 1);
    expect(JarvisService.instance.lastJarvisSpeech, startsWith('It is '));
    expect(olderAnswered, isFalse);
    runs.tap(chosen, 'Yes');
    expect(await answer, 'Yes');
    expect(olderAnswered, isFalse);
    runs.tap(older, 'No');
    expect(await old, 'No');
  });

}

class _LockDuringRead implements SemanticScorer {
  _LockDuringRead(this.lock);
  final void Function() lock;

  @override
  Future<Map<String, double>> score(String query, List<MemoryEntry> live) async {
    lock();
    return {};
  }
}