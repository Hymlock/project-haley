import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const wake = MethodChannel('com.local.haley/jarvis_wake');
  const localVoice = MethodChannel('com.local.haley/local_voice');

  Future<void> event(String kind, [String value = '']) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      wake.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('event', {kind: value}),
      ),
      (_) {},
    );
  }

  test('a manual start is not Listening until Android opens capture', () async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final messenger = binding.defaultBinaryMessenger;
    final nativeCalled = Completer<void>();
    final startReply = Completer<bool>();
    messenger.setMockMethodCallHandler(wake, (call) async {
      if (call.method == 'startManual') {
        nativeCalled.complete();
        return startReply.future;
      }
      return true;
    });
    messenger.setMockMethodCallHandler(localVoice, (_) async => null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('flutter_tts'),
      (_) async => 1,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.privateagent/speech'),
      (_) async => true,
    );
    final jarvis = JarvisService.instance;
    await jarvis.attachWakeTransport();
    final start = jarvis.toggleListening();
    await nativeCalled.future;
    expect(jarvis.statusMessage, contains('Getting the microphone ready'));
    expect(jarvis.phase, isNot(JarvisPhase.listening));

    // The native callback may arrive before startManual's acknowledgment.
    await event('captureOpened');
    expect(jarvis.statusMessage, 'Listening locally');
    expect(jarvis.phase, JarvisPhase.listening);
    startReply.complete(true);
    await start;
    expect(jarvis.statusMessage, 'Listening locally');

    await event(
      'stopped',
      'Speech took too long to get ready. Please try again.',
    );
    expect(jarvis.statusMessage, contains('Please try again'));
    expect(jarvis.phase, isNot(JarvisPhase.listening));
    await event('captureOpened');
    expect(jarvis.phase, isNot(JarvisPhase.listening));

    // The day's greeting never starts over a conversation that is already open.
    messenger.setMockMethodCallHandler(wake, (_) async => true);
    await jarvis.toggleListening();
    await event('captureOpened');
    final said = jarvis.lastJarvisSpeech;
    await jarvis.speakGreeting(force: true);
    expect(jarvis.lastJarvisSpeech, said);
    expect(jarvis.phase, JarvisPhase.listening);

    // Another app had the microphone: said on her screen, not left as silence.
    await event('stopped', 'Another app is using the microphone, so I may not hear you.');
    expect(jarvis.statusMessage, contains('Another app is using the microphone'));
    expect(jarvis.lastJarvisSpeech, contains('Another app is using the microphone'));
  });
}
