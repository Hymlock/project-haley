import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/air_gesture_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final svc = AirGestureService.instance;
  const channel = MethodChannel('haley/air_gestures');
  void mock(Future<Object?> Function(MethodCall) read) =>
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, read);

  setUp(() => svc.voiceFeedback = false);
  tearDown(() async {
    mock((_) async => true);
    await svc.stop(announce: false);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test('false, absent and broken Android sensor readbacks never arm gestures', () async {
    mock((_) async => false);
    expect(await svc.start(), isFalse);
    mock((_) async => null);
    expect(await svc.start(), isFalse);
    mock((_) async => throw PlatformException(code: 'sensor-unavailable'));
    expect(await svc.start(), isFalse);
    expect(svc.isEnabled, isFalse);
    expect(svc.statusMessage, contains('did not start'));
  });

  test('only Android yes arms; stop acknowledgement and late events are distinct', () async {
    mock((_) async => true);
    expect(await svc.start(), isTrue);
    expect(svc.statusMessage, 'Air gestures are on.');
    final oldCount = svc.gestureCount;
    expect(await svc.stop(), isFalse);
    await svc.handleNativeCall(const MethodCall('gesture', {'gesture': 'wave'}));
    expect(svc.gestureCount, oldCount);
    expect(svc.statusMessage, 'Air gestures are off.');
  });

  test('a late start result cannot override Stop; refusal does not invent a successful stop', () async {
    final pending = Completer<Object?>();
    mock((call) async => call.method == 'start' ? pending.future : false);
    final start = svc.start();
    await svc.stop();
    pending.complete(true);
    expect(await start, isFalse);
    expect(svc.statusMessage, contains('could not confirm'));
  });
}

