import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/personality_service.dart';
import 'package:private_agent/services/voice_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const bundled = MethodChannel('com.local.haley/local_voice');
  const system = MethodChannel('flutter_tts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('the inherited persona identifies as Haley while crediting Jarvis', () {
    final persona = PersonalityService.instance;
    expect(persona.buildPersonaPrompt(), contains('You are Haley'));
    expect(persona.buildPersonaPrompt(), isNot(contains('You are Jarvis')));
    expect(persona.buildPersonaPrompt(), contains('made by Hymlock Groves'));
    expect(persona.getCreatorAnswer(), contains('Hymlock Groves'));
    expect(persona.getCreatorAnswer(), contains('original Jarvis project'));
    expect(persona.getCreatorAnswer(), contains('MIT licence'));
  });

  for (final didPlay in [true, false]) {
    test(
      'Android bundled speech does not switch voices (played: $didPlay)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final bundledCalls = <MethodCall>[];
        final systemCalls = <MethodCall>[];
        messenger.setMockMethodCallHandler(system, (call) async {
          systemCalls.add(call);
          return true;
        });
        messenger.setMockMethodCallHandler(bundled, (call) async {
          bundledCalls.add(call);
          return switch (call.method) {
            'available' => true,
            'speakOutputOnly' => didPlay,
            _ => null,
          };
        });
        try {
          await VoiceService.instance.speak('Hello, this is Haley.');
          expect(
            bundledCalls
                .singleWhere((call) => call.method == 'speakOutputOnly')
                .arguments,
            'Hello, this is Haley.',
          );
          expect(systemCalls.where((call) => call.method == 'speak'), isEmpty);
          expect(VoiceService.instance.isSpeaking.value, isFalse);
        } finally {
          messenger.setMockMethodCallHandler(bundled, null);
          messenger.setMockMethodCallHandler(system, null);
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}
