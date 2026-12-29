import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final mock =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const screen = MethodChannel('com.privateagent/accessibility');
  const tts = MethodChannel('flutter_tts');

  test(
    'unmatched ordinary talk uses the selected conversation provider once',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      SharedPreferences.setMockInitialValues({
        'haley_online_allowed': true,
        'ai_provider': 'openai',
      });
      await SettingsService.instance.init();
      await SettingsService.instance.refresh();
      final ai = AiService.instance;
      final old = ai.chatModelForTest;
      final history = <List<Map<String, dynamic>>>[];
      ai.chatModelForTest = () async => 'online';
      ai.onlineForTest = (messages) async {
        history.add(messages);
        return 'Stone and timber make a lovely combination.';
      };
      mock.setMockMethodCallHandler(tts, (_) async => 1);
      mock.setMockMethodCallHandler(screen, (call) async {
        if (call.method == 'frontPackage') return 'test.launcher';
        if (call.method == 'homePackages') return ['test.launcher'];
        if (call.method == 'dumpScreen') return const [];
        return null;
      });
      addTearDown(() {
        ai.chatModelForTest = old;
        ai.onlineForTest = null;
        debugDefaultTargetPlatformOverride = null;
        mock.setMockMethodCallHandler(tts, null);
        mock.setMockMethodCallHandler(screen, null);
      });
      const words = 'Stone and timber look beautiful together.';
      final app = JarvisService.instance;
      await app
          .processCommand(words, origin: JarvisTurnOrigin.ownerTyped)
          .timeout(const Duration(seconds: 8));
      expect(
        app.lastJarvisSpeech,
        'Stone and timber make a lovely combination.',
      );
      expect(history, hasLength(1));
      expect(history.single.last['content'], words);
      expect(
        history.single.first['content'],
        isNot(contains('AVAILABLE PROTOCOLS')),
      );
    },
  );
}
