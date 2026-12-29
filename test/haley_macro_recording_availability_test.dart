import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/macro_recorder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('com.privateagent/accessibility');
  final recorder = MacroRecorderService.instance;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'missing, disabled or unconfirmed Android recording never shows as active',
    () async {
      for (final reply in <Object?>[
        null,
        false,
        PlatformException(code: 'SERVICE_OFF'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'startMacroRecording') return null;
          if (reply is PlatformException) throw reply;
          return reply;
        });
        expect(await recorder.startRecording('Test routine'), isFalse);
        expect(recorder.isRecording, isFalse);
        expect(recorder.activeMacroGoal, isNull);
        expect(recorder.recordingStartedAt, isNull);
      }
      messenger.setMockMethodCallHandler(channel, null);
      expect(await recorder.startRecording('Test routine'), isFalse);
    },
  );

  test('bare and named macro starts take the same handler on both surfaces', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    HaleyHeadlessTurn.cardUnlocked = true;
    const tts = MethodChannel('flutter_tts');
    const voice = MethodChannel('com.local.haley/local_voice');
    messenger.setMockMethodCallHandler(tts, (_) async => 1);
    messenger.setMockMethodCallHandler(voice, (_) async => true);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'startMacroRecording') {
        calls.add(call.method);
        return true;
      }
      if (call.method == 'stopMacroRecording') return <Object?>[];
      return null;
    });
    addTearDown(() async {
      if (recorder.isRecording) await recorder.stopRecording();
      HaleyHeadlessTurn.cardUnlocked = false;
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(tts, null);
      messenger.setMockMethodCallHandler(voice, null);
    });
    final card = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    for (final words in ['record macro', 'teach Haley Synthetic name']) {
      await JarvisService.instance.processCommand(words, origin: JarvisTurnOrigin.ownerTyped);
      final screen = JarvisService.instance.lastJarvisSpeech;
      expect(screen, startsWith('I am watching.'));
      expect(recorder.activeMacroGoal, words == 'record macro' ? 'Custom Task' : 'Synthetic name');
      await recorder.stopRecording();
      final wake = await card.run(words);
      expect(wake['spoken'], screen);
      await recorder.stopRecording();
    }
    await JarvisService.instance.processCommand('run macro an example that is not saved', origin: JarvisTurnOrigin.ownerTyped);
    expect(JarvisService.instance.lastJarvisSpeech, contains('do not have a skill'));
    expect((await card.run('run macro an example that is not saved'))['spoken'], JarvisService.instance.lastJarvisSpeech);
    const media = MethodChannel('haley/media');
    const pkg = 'test.maps';
    final launches = <String>[];
    messenger.setMockMethodCallHandler(media, (call) async {
      if (call.method == 'launch') {
        launches.add(pkg);
        return {'status': 'OK'};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(media, null));
    await HaleyTaughtSkills.instance.keep(TaughtSkill(id: 'demo', name: 'Synthetic Map',
        acts: [SkillAct('open_app', {'package': pkg, 'label': 'Synthetic Map'})]));
    await JarvisService.instance.processCommand('run macro Synthetic Map', origin: JarvisTurnOrigin.ownerTyped);
    final screen = JarvisService.instance.lastJarvisSpeech;
    expect(launches, [pkg]);
    expect((await card.run('run macro Synthetic Map'))['spoken'], screen);
    expect(launches, [pkg, pkg]);
    expect(await recorder.startRecording('Another synthetic recording'), isTrue);
    await JarvisService.instance.processCommand('replay macro an example', origin: JarvisTurnOrigin.ownerTyped);
    expect(JarvisService.instance.lastJarvisSpeech, contains('Finish the demonstration'));
    expect((await card.run('replay macro an example'))['spoken'], JarvisService.instance.lastJarvisSpeech);
    await recorder.stopRecording();
    expect(HaleyHeadlessTurn.macroWants('start recording'), isFalse);
    final queue = await runZoned(() => HaleyHeadlessTurn.macroAnswer('record macro'),
        zoneValues: {HaleyDocumentTools.turnKey: Object()});
    expect(queue, contains('did not start watching'));
    expect(calls, List.filled(5, 'startMacroRecording'));
  });

  test(
    'confirmed start shows active but an empty capture is never saved',
    () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'frontPackage' || call.method == 'homePackages') return null;
        calls.add(call.method);
        return call.method == 'startMacroRecording' ? true : <Object?>[];
      });
      expect(await recorder.startRecording('Test routine'), isTrue);
      expect(recorder.isRecording, isTrue);
      expect(await recorder.startRecording('Duplicate'), isFalse);
      expect(await recorder.stopRecording(), isNull);
      expect(recorder.isRecording, isFalse);
      expect(recorder.activeMacroGoal, isNull);
      expect(recorder.recordingStartedAt, isNull);
      expect(calls, ['startMacroRecording', 'stopMacroRecording']);
    },
  );
}
