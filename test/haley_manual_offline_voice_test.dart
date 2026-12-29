import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const wake = MethodChannel('com.local.haley/jarvis_wake');
  const voice = MethodChannel('com.local.haley/local_voice');
  const legacy = MethodChannel('com.privateagent/speech');

  test(
    'HUD tap starts and stops packaged capture, never the legacy recognizer',
    () async {
      SharedPreferences.setMockInitialValues({});
      const codec = StandardMethodCodec();
      final nativeStarts = <String>[];
      final legacyCalls = <String>[];
      var allow = true;
      messenger.setMockMethodCallHandler(wake, (call) async {
        nativeStarts.add(call.method);
        return call.method == 'ready' || allow;
      });
      messenger.setMockMethodCallHandler(voice, (call) async {
        if (call.method == 'wakeStatus') return {'label': 'Hey Haley'};
        if (call.method == 'stop') nativeStarts.add('stop');
        return true;
      });
      messenger.setMockMethodCallHandler(legacy, (call) async {
        legacyCalls.add(call.method);
        return true;
      });
      messenger.setMockMethodCallHandler(
        const MethodChannel('flutter_tts'),
        (call) async => true,
      );
      final jarvis = JarvisService.instance;
      await jarvis.attachWakeTransport();
      expect(await jarvis.startListening(manual: true), isFalse);
      expect(nativeStarts, ['ready']);
      await jarvis.toggleListening();
      expect(nativeStarts, ['ready', 'startManual']);
      expect(jarvis.statusMessage, contains('Getting the microphone ready'));
      await messenger.handlePlatformMessage(
        wake.name,
        codec.encodeMethodCall(const MethodCall('event', {'captureOpened': ''})),
        (_) {},
      );
      expect(jarvis.statusMessage, 'Listening locally');
      // Native barge-in must leave the conversation open, not stop capture.
      await messenger.handlePlatformMessage(
        wake.name,
        codec.encodeMethodCall(const MethodCall('event', {'barge': ''})),
        (_) {},
      );
      expect(jarvis.statusMessage, 'Listening locally');
      expect(nativeStarts, ['ready', 'startManual']);
      await jarvis.toggleListening();
      expect(nativeStarts, ['ready', 'startManual', 'stop']);
      allow = false;
      await jarvis.toggleListening();
      expect(nativeStarts.last, 'startManual');
      expect(jarvis.statusMessage, contains('Local microphone unavailable'));
      expect(legacyCalls.where((name) => name == 'startListening'), isEmpty);
      await messenger.handlePlatformMessage(
        wake.name,
        codec.encodeMethodCall(const MethodCall('event', {'stopped': ''})),
        (_) {},
      );
      // The card opened this screen with a request, and the microphone cannot start: it still runs.
      final before = nativeStarts.length;
      await messenger.handlePlatformMessage(
        wake.name,
        codec.encodeMethodCall(const MethodCall('words', 'what time is it')),
        (_) {},
      );
      expect(jarvis.lastJarvisSpeech, matches(RegExp(r'\d:\d\d')));
      expect(nativeStarts.length, before, reason: 'no microphone was needed');
    },
  );
}
