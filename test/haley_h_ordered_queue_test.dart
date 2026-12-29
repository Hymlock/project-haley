import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final mock = binding.defaultBinaryMessenger;
  const screen = MethodChannel('com.privateagent/accessibility');
  const tts = MethodChannel('flutter_tts');
  const chat = MethodChannel('com.local.haley/embedded_chat');

  test('an unclear named queue request never runs the old parallel dispatcher', () async {
    SharedPreferences.setMockInitialValues({});
    final modelCalls = <String>[];
    mock.setMockMethodCallHandler(chat, (call) async {
      modelCalls.add(call.method);
      return null;
    });
    mock.setMockMethodCallHandler(tts, (_) async => 1);
    mock.setMockMethodCallHandler(screen, (call) async {
      if (call.method == 'frontPackage') return 'test.launcher';
      if (call.method == 'homePackages') return ['test.launcher'];
      if (call.method == 'dumpScreen') return const [];
      return null;
    });
    addTearDown(() {
      for (final channel in [screen, tts, chat]) {
        mock.setMockMethodCallHandler(channel, null);
      }
    });

    final prior = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = prior);
    HaleyHeadlessTurn.cardUnlocked = true;
    const request = 'Brain dump: something about my errands and a note';
    final card = await HaleyHeadlessTurn().run(request);
    expect(card['spoken'], contains('Nothing ran'));
    final app = JarvisService.instance;
    for (final origin in [JarvisTurnOrigin.ownerTyped, JarvisTurnOrigin.ownerVoice]) {
      await app.processCommand(request, origin: origin).timeout(const Duration(seconds: 8));
      expect(app.lastJarvisSpeech, card['spoken']);
    }
    expect(modelCalls.where((call) => call.contains('generate')), isEmpty);
  });
}
