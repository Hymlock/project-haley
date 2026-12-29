import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/voice_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const bundled = MethodChannel('com.local.haley/local_voice');
  const platform = MethodChannel('flutter_tts');
  const reader = MethodChannel('haley/reader');
  final native = <MethodCall>[];
  final legacy = <MethodCall>[];
  Object? available = true;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    native.clear();
    legacy.clear();
    available = true;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(bundled, (
      call,
    ) async {
      native.add(call);
      if (call.method == 'available' && available is Exception)
        throw available!;
      return call.method == 'available' ? available : true;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (
      call,
    ) async {
      legacy.add(call);
      return 1;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      reader,
      (_) async => null,
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(bundled, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(reader, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'feature announcement and setup use the same owner voice port',
    () async {
      final voice = VoiceService.instance;
      await voice.announce('Power connected.');
      await voice.speak(
        'Setup is ready.',
        anyVoice: true,
        preserveWording: true,
      );
      expect(
        native
            .where((x) => x.method == 'speakOutputOnly')
            .map((x) => x.arguments),
        [
          'Power connected.',
          {'text': 'Setup is ready.', 'setup': true},
        ],
      );
      expect(legacy.where((x) => x.method == 'speak'), isEmpty);
    },
  );

  test(
    'unavailable Android voice never falls through to another speaker',
    () async {
      final voice = VoiceService.instance;
      for (final unavailable in [
        false,
        MissingPluginException(),
        PlatformException(code: 'VOICE_FAILED'),
      ]) {
        available = unavailable;
        await voice.speak('The words are still shown.', preserveWording: true);
      }
      expect(native.where((x) => x.method == 'speakOutputOnly'), isEmpty);
      expect(legacy.where((x) => x.method != 'stop'), isEmpty);
    },
  );

  test('incidental audio waits out the local owner conversation', () async {
    final voice = VoiceService.instance;
    final owner = Object();
    expect(await voice.reserveForLocalConversation(owner), isTrue);
    addTearDown(() => voice.releaseLocalConversation(owner));
    final spoken = <String>[];
    voice.localSpeaker = (t) async {
      spoken.add(t);
    };
    addTearDown(() => voice.localSpeaker = null);
    await voice.announce('A side event.');
    await voice.speak('The reply.', preserveWording: true);
    expect(spoken, ['The reply.']);
  });
}
