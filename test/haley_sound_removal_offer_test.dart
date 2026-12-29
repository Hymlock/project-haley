import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_sound_removal_offer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  var due = true;
  setUp(() {
    calls.clear();
    due = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('haley/sound_removal'), (call) async {
      calls.add(call.method);
      if (call.method != 'due') return null;
      final was = due;
      due = false;
      return was ? 'stays' : '';
    });
  });

  test('opening Haley never starts the Android playback consent prompt', () {
    const native = 'android/app/src/main/java/com/local/haley/agent/';
    final focus = File('${native}HaleyVisibleVoice.java').readAsStringSync()
        .split('public void setWindowFocused').last;
    expect(focus, isNot(contains('HaleyPlaybackSound.ask')));
    final playback = File('${native}HaleyPlaybackSound.java').readAsStringSync();
    expect(playback, contains('if (on) { ask(activity); return; }'));
    expect(playback, contains('m.createScreenCaptureIntent'));
    expect(playback, contains('code == RESULT_OK && data != null && on(this)'));
    final settings = File('lib/screens/settings/haley_wake_settings_screen.dart').readAsStringSync();
    expect(settings, contains('Resume sound filtering'));
    expect(settings, contains("invokeMethod<bool>('setPlaybackSound', true)"));
    // The real session, on coming back from Android's question and every second, with
    // "permission held" and "actually running" told apart; never a guessed wait after the tap.
    expect(settings, contains('if (_visible && _playback) unawaited(_refreshPlayback());'));
    expect(settings, contains('if (_playback) unawaited(_refreshPlayback());'));
    expect(settings, contains("running = got['running'] == true"));
    expect(settings, contains('Sound filtering is ready (permission held).'));
    expect(settings, contains('Sound filtering is on: removing what the phone plays now.'));
    expect(settings, isNot(contains('Duration(seconds: 2)')));
    final voice = File('${native}HaleyVoiceSettings.java').readAsStringSync();
    expect(voice, contains('"running", HaleyPlaybackSound.running()'));
  });

  test('suggested once, and a yes turns it on', () async {
    final offer = HaleySoundRemovalOffer();
    expect(await offer.offer('It is 4 PM.'), 'It is 4 PM. ${HaleySoundRemovalOffer.question(stays: true)}');
    expect(HaleySoundRemovalOffer.question(stays: true), contains('icon stays while it is on'));
    expect(await offer.answer('yes please'), allOf(startsWith('Sound removal is on.'), contains('icon stays while it is on')));
    expect(calls, ['due', 'set']);
    expect(await offer.offer('It is 4 PM.'), 'It is 4 PM.');
    expect(await offer.answer('yes'), isNull);
  });

  test('a no is remembered, and another request just goes on', () async {
    final offer = HaleySoundRemovalOffer();
    await offer.offer('Done.');
    expect(await offer.answer('no thanks'), startsWith('Okay'));
    expect(calls, ['due', 'declined']);
    due = true;
    await offer.offer('Done.');
    expect(await offer.answer('what time is it'), isNull);
    expect(calls, isNot(contains('set')));
  });

  test('never on top of another question', () async {
    expect(await HaleySoundRemovalOffer().offer('Which one?'), 'Which one?');
    expect(calls, isEmpty);
  });
}
