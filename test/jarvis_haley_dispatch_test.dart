import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_translation.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a Haley feature request on the wake route is answered by the shared dispatcher, not the model',
    () async {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const wake = MethodChannel('com.local.haley/jarvis_wake');
      const voice = MethodChannel('com.local.haley/local_voice');
      const codec = StandardMethodCodec();
      Future<void> incoming(String name, [Object? args]) async {
        await messenger.handlePlatformMessage(
          wake.name,
          codec.encodeMethodCall(MethodCall(name, args)),
          (_) {},
        );
      }

      int starts = 0, replies = 0, chats = 0, version = 0;
      String? payload;
      final spoken = <String>[];
      var cancelNext = false;
      messenger.setMockMethodCallHandler(const MethodChannel('haley/owner_memory'), (call) async {
        if (call.method == 'commit') {
          expect(call.arguments['expected'], version);
          payload = call.arguments['payload'] as String;
          version++;
        } else {
          expect(call.method, 'load');
        }
        return {'status': version == 0 ? 'EMPTY' : 'OK', 'version': version, 'payload': payload};
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.local.haley/embedded_chat'),
        (call) async {
          expect(call.method, anyOf('chat', 'chatFull'));
          expect(
            (call.arguments as List).last['content'],
            'tell me about cats',
          );
          chats++;
          return 'Local model reply';
        },
      );
      messenger.setMockMethodCallHandler(wake, (call) async {
        if (call.method == 'start') starts++;
        return true;
      });
      for (final name in [
        'flutter_tts',
        'com.privateagent/speech',
        'haley/bubble',
      ]) {
        messenger.setMockMethodCallHandler(
          MethodChannel(name),
          (call) async => true,
        );
      }
      messenger.setMockMethodCallHandler(voice, (call) async {
        if (call.method == 'wakeStatus') return {'label': 'Hello Juniper'};
        if (call.method == 'speakTracked') {
          spoken.add(call.arguments as String);
          final id = 'reply-${++replies}';
          final end = cancelNext ? 'speechCancelled' : 'spoken';
          cancelNext = false;
          Future.microtask(() async {
            if (end == 'spoken') await incoming('event', {'playbackRequested': id});
            await incoming('event', {end: id});
          });
          return id;
        }
        return true;
      });
      final models = HaleyModelManager(memory: () async => const MemoryInfo(availableBytes: 8 << 30, lowMemory: false));
      HaleyIntercepts.instance = HaleyIntercepts(
        models: models,
        workflows: LearnedWorkflows(approvedNames: () => const []),
        pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (o, t, p) async => t),
        runWorkflow: (n) async => n,
        extra: firstSliceAnswerers(translation: HaleyTranslation((text, from, to) async => {'ok': true, 'result': 'Hola'})),
      );
      addTearDown(() => HaleyIntercepts.instance = null);
      final jarvis = JarvisService.instance;
      await jarvis.attachWakeTransport();
      await incoming('wake');
      await incoming('event', {'transcript': 'Hello Juniper, translate hello to Spanish'});
      expect(spoken.last, 'Hola');
      expect(chats, 0);
      expect(jarvis.isInFollowUp, isTrue);
      await incoming('event', {'captureEnd': ''});
      await incoming('event', {'transcript': 'tell me about cats'});
      // haleyGeneratedVoiceReply may add a terminal '.' for TTS (speech_text pause).
      expect(spoken.last, anyOf('Local model reply', 'Local model reply.'));
      expect(chats, 1);
      expect(cancelNext, isFalse);
      expect(starts, 1);
      // The spoken chat turn is kept as a conversation episode, and no fact came of it.
      expect(payload, contains('"u":"tell me about cats"'));
      expect(payload, contains('"entries":[]'));
      expect(version, 1);
    },
  );
}
