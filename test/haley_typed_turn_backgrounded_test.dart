import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Emulator, Dec 9: a typed request that opened the live camera put Haley in the background,
// which ended the typed lane mid-turn. Home then kept the old reply and "computing" for good.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('a typed request that sends Haley to the background still shows its answer and settles', () async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (_) async => true);
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (_) async => 1);
    HaleyIntercepts.instance = HaleyIntercepts(
      models: HaleyModelManager(memory: () async => const MemoryInfo(availableBytes: 8 << 30, lowMemory: false)),
      workflows: LearnedWorkflows(approvedNames: () => const []),
      pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (o, t, p) async => ''),
      runWorkflow: (_) async => '',
      extra: [
        (
          wants: (text) => text == 'open my camera fixture',
          answerer: TurnAnswerer('synthetic camera', (text) async {
            // What Home does when another screen covers it.
            JarvisService.instance.expireTypedMemoryReadBack(reason: 'lifecycle:paused');
            return const HaleyTurnResult('The camera is on.');
          }),
        ),
      ],
    );
    addTearDown(() => HaleyIntercepts.instance = null);
    final jarvis = JarvisService.instance;
    await jarvis.processCommand('open my camera fixture', origin: JarvisTurnOrigin.ownerTyped)
        .timeout(const Duration(seconds: 4));
    expect(jarvis.lastJarvisSpeech, 'The camera is on.');
    expect(jarvis.phase, isNot(JarvisPhase.thinking));
  });
}
