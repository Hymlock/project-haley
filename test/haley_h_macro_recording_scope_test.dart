import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/macro_recorder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final mock = binding.defaultBinaryMessenger;
  const native = MethodChannel('com.privateagent/accessibility');
  const tts = MethodChannel('flutter_tts');
  const chat = MethodChannel('com.local.haley/embedded_chat');
  final recorder = MacroRecorderService.instance;
  late bool watching;
  late int stops;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    watching = false;
    stops = 0;
    mock.setMockMethodCallHandler(tts, (_) async => 1);
    mock.setMockMethodCallHandler(chat, (_) async => null);
    mock.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'startMacroRecording':
          return watching = true;
        case 'isMacroRecording':
          return watching;
        case 'stopMacroRecording':
          watching = false;
          stops++;
          return const [];
        case 'frontPackage':
          return 'test.launcher';
        case 'homePackages':
          return ['test.launcher'];
        case 'dumpScreen':
          return const [];
      }
      return null;
    });
  });

  tearDown(() async {
    if (recorder.isRecording) await recorder.cancelRecording();
    for (final channel in [native, tts, chat]) {
      mock.setMockMethodCallHandler(channel, null);
    }
  });

  test(
    'video stop never finishes a macro; an explicit save still does',
    () async {
      expect(await recorder.startRecording('Synthetic demonstration'), true);
      final jarvis = JarvisService.instance;
      await jarvis
          .processCommand(
            'stop recording video',
            origin: JarvisTurnOrigin.ownerVoice,
          )
          .timeout(const Duration(seconds: 8));
      expect(stops, 0);
      expect(recorder.isRecording, true);
      await jarvis
          .processCommand('save macro', origin: JarvisTurnOrigin.ownerVoice)
          .timeout(const Duration(seconds: 8));
      expect(stops, 1);
      expect(recorder.isRecording, false);
      expect(
        jarvis.lastJarvisSpeech,
        contains('did not see anything to learn'),
      );
    },
  );
}
