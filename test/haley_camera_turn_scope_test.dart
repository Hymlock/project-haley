import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_live_camera.dart';

class _Camera implements LiveCameraEngine {
  final calls = <String>[];
  final received = <Map<String, Object?>>[];
  Future<Map<String, Object?>> Function()? openGate;
  Future<Map<String, Object?>> Function()? frameGate;
  Future<void> Function(String caption)? captionGate;

  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    calls.add(method);
    if (method == 'photo') received.add(args);
    if (method == 'open' && openGate != null) return openGate!();
    if (method == 'frame' && frameGate != null) return frameGate!();
    if (method == 'caption') await captionGate?.call(args['text'] as String);
    if (method == 'held') return {'ok': false, 'status': 'NO'};
    return {'ok': true};
  }
}

void main() {
  test('an earlier countdown cannot take a photo in a reopened camera preview', () async {
    final camera = _Camera();
    final arrived = Completer<void>();
    final release = Completer<void>();
    camera.captionGate = (caption) async {
      if (caption != '3' || arrived.isCompleted) return;
      arrived.complete();
      await release.future;
    };
    final haley = HaleyLiveCamera(engine: camera, tick: Duration.zero);
    final old = haley.answer('take a picture in three seconds');
    await arrived.future.timeout(const Duration(seconds: 2));
    expect(await haley.answer('close the camera'), contains('Closed'));
    expect(await haley.answer('open my camera'), contains('Point me'));
    release.complete();
    await old;
    expect(camera.calls, isNot(contains('photo')));
  });

  test('an active timed photo supplies exactly its Android capture receipt', () async {
    final camera = _Camera()..openGate = () async => {'ok': true, 'captureReceipt': 37};
    final haley = HaleyLiveCamera(engine: camera, tick: Duration.zero);
    expect(await haley.answer('take a picture in three seconds'), startsWith('Took the picture'));
    expect(camera.received, [{'captureReceipt': 37}]);
  });

  test('a frame that arrives after cancellation never enters the vision model', () async {
    final admitted = Completer<void>();
    final frame = Completer<Map<String, Object?>>();
    final camera = _Camera()..frameGate = () {
      admitted.complete();
      return frame.future;
    };
    var current = true, inferences = 0;
    final haley = HaleyLiveCamera(engine: camera, vision: (_, __) async {
      inferences++;
      return 'Synthetic model output.';
    });
    final pending = haley.answer('open my camera and tell me what this is', stillActive: () => current);
    await admitted.future.timeout(const Duration(seconds: 2));
    current = false;
    frame.complete({'ok': true, 'image': Uint8List.fromList([1, 2, 3])});
    expect(await pending, isNot(contains('Synthetic model output')));
    expect(inferences, 0, reason: 'cancelled work should not even start inference');
  });

  test('a cancelled vision failure does not start fallback OCR', () async {
    final camera = _Camera()..frameGate = () async => {'ok': true, 'image': Uint8List.fromList([1])};
    var current = true;
    final haley = HaleyLiveCamera(engine: camera, vision: (_, __) async {
      current = false;
      throw StateError('Synthetic vision failure');
    });
    await haley.answer('open my camera and tell me what this is', stillActive: () => current);
    expect(camera.calls, isNot(contains('readText')));
  });

  test('cancellation while a camera opens stops a compound request before capture', () async {
    final camera = _Camera();
    final arrived = Completer<void>();
    final opening = Completer<Map<String, Object?>>();
    camera.openGate = () {
      arrived.complete();
      return opening.future;
    };
    var current = true;
    final haley = HaleyLiveCamera(engine: camera, tick: Duration.zero);
    final stopped = haley.answer('take a photo and read it to me', stillActive: () => current);
    await arrived.future.timeout(const Duration(seconds: 2));
    current = false;
    opening.complete({'ok': true});
    await stopped;
    expect(camera.calls, isNot(contains('photo')));
    expect(camera.calls, isNot(contains('readText')));
  });
}