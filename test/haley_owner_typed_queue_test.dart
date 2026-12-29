import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:private_agent/services/voice_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'owner typed queued cancellation never submits the cancelled command',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = binding.defaultBinaryMessenger;
      Completer<bool>? talking;
      Completer<void>? outputStarted;
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.local.haley/local_voice'),
        (call) async {
          if (call.method == 'cancelOutputOnly' && talking?.isCompleted == false) talking!.complete(false);
          if (call.method == 'speakOutputOnly' && talking != null) {
            if (outputStarted?.isCompleted == false) outputStarted!.complete();
            return talking!.future;
          }
          return true;
        },
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('flutter_tts'),
        (_) async => 1,
      );
      final runs = HaleyRuns.instance..resetForTest();
      final saved = HaleyRuns.jobs;
      HaleyRuns.jobs = () async => null;
      addTearDown(() {
        runs.resetForTest();
        HaleyRuns.jobs = saved;
      });
      const proposalWords = 'Gamma orchard fixture';
      final openedProposal = Completer<void>();
      final makeProposal = Completer<void>();
      const firstWords = 'Alpha orchard fixture';
      const secondWords = 'Beta orchard fixture';
      final release = Completer<void>();
      final arrived = Completer<void>();
      final inputs = <String>[];

      HaleyIntercepts.instance = HaleyIntercepts(
        models: HaleyModelManager(
          memory: () async =>
              const MemoryInfo(availableBytes: 8 << 30, lowMemory: false),
        ),
        workflows: LearnedWorkflows(approvedNames: () => const []),
        pipeline: HaleyPipelineVoice(
          saved: () => {},
          modelAction: (o, t, p) async => '',
        ),
        runWorkflow: (_) async => '',
        extra: [
          (
            wants: (text) =>
                text == firstWords ||
                text == secondWords ||
                text == proposalWords,
            answerer: TurnAnswerer('synthetic', (text) async {
              inputs.add(text);
              if (text == firstWords) {
                arrived.complete();
                await release.future;
              }
              if (text == proposalWords) {
                openedProposal.complete();
                await makeProposal.future;
                JarvisService.instance.typedMemoryReadBack =
                    const TypedMemoryReadBack(
                      id: 'synthetic-card',
                      text: 'Save a fixture?',
                      armed: true,
                    );
              }
              return const HaleyTurnResult('A fixture result.');
            }),
          ),
        ],
      );
      addTearDown(() => HaleyIntercepts.instance = null);
      final jarvis = JarvisService.instance;
      final first = jarvis.processCommand(
        firstWords,
        origin: JarvisTurnOrigin.ownerTyped,
      );
      await arrived.future.timeout(const Duration(seconds: 4));
      final second = jarvis.processCommand(
        secondWords,
        origin: JarvisTurnOrigin.ownerTyped,
      );
      final pending = runs.runs.firstWhere((r) => r.said == secondWords);
      expect(pending.shown, isTrue);
      expect(pending.steps.single.state, RunState.queued);
      expect(pending.steps.single.startedAt, isNull);
      pending.cancelRest();
      expect(pending.steps.single.state, RunState.cancelled);
      release.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 4));
      expect(inputs, [firstWords]);
      expect(
        runs.runs.firstWhere((r) => r.said == firstWords).steps.single.state,
        RunState.done,
      );

      // A reply typed while a different turn is still working cannot be
      // reassigned to the card that that different turn will produce later.
      final proposing = jarvis.processCommand(
        proposalWords,
        origin: JarvisTurnOrigin.ownerTyped,
      );
      await openedProposal.future.timeout(const Duration(seconds: 4));
      final early = jarvis.processCommand(
        'yes',
        origin: JarvisTurnOrigin.ownerTyped,
      );
      makeProposal.complete();
      await Future.wait([proposing, early]).timeout(const Duration(seconds: 4));
      expect(jarvis.lastJarvisSpeech, contains('not ready when you sent it'));
      expect(jarvis.typedMemoryReadBack?.id, 'synthetic-card');
      jarvis.expireTypedMemoryReadBack();

      // Asked while she is still saying a long answer: she stops and does it.
      talking = Completer<bool>();
      outputStarted = Completer<void>();
      inputs.clear();
      final long = jarvis.processCommand(secondWords, origin: JarvisTurnOrigin.ownerTyped);
      final enteredOutput = await Future.any([
        outputStarted.future.then((_) => true),
        long.then((_) => false),
      ]).timeout(const Duration(seconds: 6));
      expect(enteredOutput, isTrue,
          reason: 'the reply must enter the held native output, not finish early: ${jarvis.lastJarvisSpeech}');
      expect(VoiceService.instance.saying, isTrue);
      final next = jarvis.processCommand(secondWords, origin: JarvisTurnOrigin.ownerTyped);
      await long.timeout(const Duration(seconds: 4));
      talking = null;
      await next.timeout(const Duration(seconds: 4));
      expect(inputs, [secondWords, secondWords]);

      // Stopped while her words are still being made ready: they are not said afterwards.
      var said = 0;
      messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (call) async {
        if (call.method == 'speakOutputOnly') said++;
        return true;
      });
      final late = VoiceService.instance.speak('An answer nobody waits for any more.');
      await VoiceService.instance.stopSpeaking();
      await late.timeout(const Duration(seconds: 4));
      expect(said, 0);
      await VoiceService.instance.speak('The next one.');
      expect(said, 1);
    },
  );
}
