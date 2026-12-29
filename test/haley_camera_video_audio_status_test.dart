import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_live_camera.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  _filmingFromThePhone();
  for (final wake in [false, true]) {
    test('silent camera recording announces that microphone audio is off (wake=$wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      addTearDown(() => haleyLiveCameraForTest = null);
      var attempts = 0;
      h.answers['haley/live_camera.open'] = (_) => {'ok': true};
      h.answers['haley/live_camera.startVideo'] = (_) {
        attempts++;
        return {'ok': true, 'audioEnabled': false};
      };
      h.answers['haley/live_camera.stopVideo'] = (_) => {'ok': true, 'savedVideo': true};
      h.answers['haley/live_camera.status'] = (_) => {'ok': true, 'recording': attempts > 0};
      if (wake) { await h.card('open my camera and record video'); }
      else { await h.screen('open my camera and record video'); }
      expect(h.spoken, allOf(contains('Recording without sound'), contains('Microphone permission')));
      expect(attempts, 1);
      expect(h.asked, isEmpty);
      expect(h.result['launch'], isNull);
      if (wake) { await h.card('stop recording video'); }
      else { await h.screen('stop recording video'); }
      expect(h.spoken, contains('video is saved'));
      expect(attempts, 1);
    });
  }

  test('while she films, the stop she asks for stops the video, on the screen and on the card', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    addTearDown(() => haleyLiveCameraForTest = null);
    h.answers['haley/live_camera.open'] = (_) => {'ok': true, 'fresh': true};
    h.answers['haley/live_camera.startVideo'] = (_) => {'ok': true};
    h.answers['haley/live_camera.stopVideo'] = (_) => {'ok': true, 'savedVideo': true};
    for (final wake in [false, true]) {
      for (final stop in ['stop recording', 'stop the recording', 'stop the video', 'stop recording video']) {
        if (wake) { await h.card('start recording a video'); } else { await h.screen('start recording a video'); }
        expect(h.spoken, contains('Say stop recording'));
        if (wake) { await h.card(stop); } else { await h.screen(stop); }
        expect(h.spoken, 'Stopped. The video is saved to your Haley folder.', reason: '${wake ? 'card' : 'screen'}: $stop');
        if (stop == 'stop recording video') {
          // An explicit sound stop stays with the studio, even while the camera films.
          if (wake) { await h.card('start recording a video'); } else { await h.screen('start recording a video'); }
          final before = h.trace.where((x) => x == 'haley/live_camera.stopVideo').length;
          if (wake) { await h.card('stop recording audio'); } else { await h.screen('stop recording audio'); }
          expect(h.trace.where((x) => x == 'haley/live_camera.stopVideo').length, before, reason: 'stop recording audio');
          if (wake) { await h.card('stop recording video'); } else { await h.screen('stop recording video'); }
        }
        if (wake) { await h.card('close the camera'); } else { await h.screen('close the camera'); }
      }
    }
  });
}

void _filmingFromThePhone() {
  test('a video started or stopped anywhere (the other side, the Record button) moves the stop words', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/live_camera');
    m.setMockMethodCallHandler(channel, (_) async => {'ok': true, 'status': 'OK'});
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    final camera = HaleyLiveCamera()..follow();
    await Future<void>.delayed(Duration.zero);
    Future<void> tell(String method, Object? arguments) => m.handlePlatformMessage(
        'haley/live_camera', const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)), (_) {});
    expect(camera.takes('stop recording'), isFalse, reason: 'not filming: the sound recorder keeps it');
    await tell('filming', true);
    expect(camera.takes('stop recording'), isTrue);
    expect(camera.takes('stop the video'), isTrue);
    await tell('filming', false);
    expect(camera.takes('stop recording'), isFalse);
    await tell('filming', true);
    await tell('showing', false);
    expect(camera.takes('stop recording'), isFalse, reason: 'the camera closed');
  });

  test('an older status reading does not undo a newer word from the camera', () async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/live_camera');
    final reply = Completer<Object?>();
    m.setMockMethodCallHandler(channel, (_) => reply.future);
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
    final camera = HaleyLiveCamera()..follow();
    Future<void> tell(String method, Object? arguments) => m.handlePlatformMessage(
        'haley/live_camera', const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)), (_) {});
    await tell('filming', true);
    reply.complete({'ok': true, 'status': 'OK'}); // read before the video started
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(camera.recording, isTrue);
    expect(camera.takes('stop recording'), isTrue);
  });
}
