import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_live_camera.dart';

import 'support/haley_both_ways.dart';

final class _NativePreview implements LiveCameraEngine {
  final calls = <String>[];
  final image = Uint8List.fromList([8, 19, 31]);
  bool visible = true;
  int revision = 7;

  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    calls.add(method);
    if (method == 'status') {
      return {'ok': visible, 'status': visible ? 'OK' : 'CLOSED',
        if (visible) 'previewRevision': revision};
    }
    if (method == 'open') return {'ok': false, 'message': 'Unexpected open in the fixture.'};
    if (method == 'frame' || method == 'caption') {
      if (!visible || args['previewRevision'] != revision) return {'ok': false, 'status': 'CHANGED'};
      return {'ok': true, 'previewRevision': revision,
        if (method == 'frame') 'image': image};
    }
    return {'ok': false};
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const query = 'describe what you see';

  Future<void> wake(HaleyBothWays h, {bool locked = false}) async {
    await HaleyAsk.nativeCard(query, source: AskSource.ownerTyped, locked: locked,
        nativeTurnId: null).take(() => h.card(query, unlocked: !locked, dispatchFromHome: true));
  }

  test('a cold app or wake engine describes the already-visible preview without opening a camera', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final native = _NativePreview();
    var seen = 0;
    final cam = HaleyLiveCamera(engine: native, vision: (bytes, words) async {
      expect(bytes, same(native.image));
      seen++;
      return 'Synthetic red toolbox.';
    });
    haleyLiveCameraForTest = cam;
    addTearDown(() => haleyLiveCameraForTest = null);
    expect(cam.open, false);
    await h.screen(query);
    expect(h.spoken, contains('Synthetic red toolbox'));
    expect(h.asked, isEmpty);
    cam.open = false;
    await wake(h);
    expect(h.result['spoken'], contains('Synthetic red toolbox'));
    expect(h.result['privateRead'], true);
    expect(h.asked, isEmpty);
    expect(seen, 2);
    expect(native.calls, isNot(contains('open')));
    expect(native.calls, isNot(contains('photo')));
  });


  test('the live preview offers the photo model section without running a model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final native = _NativePreview();
    var readiness = 0;
    var descriptions = 0;
    h.answers['com.local.haley/vision.available'] = (_) {
      readiness++;
      return 'The local picture reader needs a 64-bit Haley build.';
    };
    h.answers['com.local.haley/vision.describe'] = (_) {
      descriptions++;
      return 'Unexpected model answer.';
    };
    haleyLiveCameraForTest = HaleyLiveCamera(engine: native);
    addTearDown(() => haleyLiveCameraForTest = null);
    await h.screen(query);
    expect(h.spoken, contains('Model selection'));
    expect(h.spoken, contains('Photo and camera understanding'));
    await wake(h);
    expect(h.result['spoken'], contains('64-bit'));
    expect(h.result['spoken'], contains('Photo and camera understanding'));
    expect(descriptions, 0);
    expect(readiness, 2);
    expect(h.asked, isEmpty);
    expect(native.calls, isNot(contains('open')));
  });

  test('a completed local description is not displayed on a rebound preview', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final native = _NativePreview();
    final started = Completer<void>(), finish = Completer<String>();
    haleyLiveCameraForTest = HaleyLiveCamera(engine: native, vision: (_, _) {
      started.complete();
      return finish.future;
    });
    addTearDown(() => haleyLiveCameraForTest = null);
    final result = wake(h);
    await started.future.timeout(const Duration(seconds: 2));
    native.revision++;
    finish.complete('Stale synthetic label');
    await result;
    expect(h.result['spoken'], contains('preview changed'));
    expect(h.result['spoken'], isNot(contains('Stale synthetic label')));
    expect(h.result['privateRead'], true);
    expect(native.calls, ['status', 'frame', 'caption']);
  });

  test('a stale local open flag cannot reopen a closed native camera or use the model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final native = _NativePreview()..visible = false;
    final cam = HaleyLiveCamera(engine: native, vision: (_, _) async {
      fail('The vision model must not run with no active preview');
    })..open = true;
    haleyLiveCameraForTest = cam;
    addTearDown(() => haleyLiveCameraForTest = null);
    await h.screen(query);
    expect(h.spoken, contains('Open Haley'));
    expect(native.calls, ['status']);
    native.calls.clear();
    await wake(h, locked: true);
    expect(h.result['spoken'], contains('Unlock'));
    expect(native.calls, isEmpty);
  });
}
