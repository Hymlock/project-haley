import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('non-local owner voice still explains the retired Multitask screen', () async {
    SharedPreferences.setMockInitialValues({});
    final messenger = binding.defaultBinaryMessenger;
    final platformCalls = <String>[];
    messenger.allMessagesHandler = (channel, handler, message) async {
      try {
        final call = const StandardMethodCodec().decodeMethodCall(message);
        platformCalls.add('$channel.${call.method}');
        if (channel == 'flutter_tts') {
          return const StandardMethodCodec().encodeSuccessEnvelope(1);
        }
        if (channel == 'com.local.haley/embedded_chat') {
          return const StandardMethodCodec().encodeSuccessEnvelope(null);
        }
      } on Object {
        // Other message codecs are irrelevant to this narrow host fixture.
      }
      return handler?.call(message);
    };
    HaleyIntercepts.instance = HaleyIntercepts(
      models: HaleyModelManager(memory: () async => const MemoryInfo(availableBytes: 8 << 30, lowMemory: false)),
      workflows: LearnedWorkflows(approvedNames: () => const []),
      pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (o, t, p) async => ''),
      runWorkflow: (_) async => '',
      extra: firstSliceAnswerers(),
    );
    addTearDown(() {
      messenger.allMessagesHandler = null;
      HaleyIntercepts.instance = null;
    });

    final jarvis = JarvisService.instance;
    for (final alias in const [
      'open brain dump', 'show brain dump', 'open multitask',
      'show multitask', 'multitask dialog', 'decoupler dialog',
    ]) {
      await jarvis.processCommand(alias, origin: JarvisTurnOrigin.ownerVoice)
          .timeout(const Duration(seconds: 10));
      expect(jarvis.lastJarvisSpeech, contains('queue card'), reason: alias);
    }
    expect(platformCalls.where((call) => call.endsWith('.launchApp') ||
        call.endsWith('.open')), isEmpty);
  });
}
