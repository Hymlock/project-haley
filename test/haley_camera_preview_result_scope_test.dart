import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_live_camera.dart';

final class _Camera implements LiveCameraEngine {
  int revision = 1;
  int ocr = 0;
  final captions = <String>[];

  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    if (args['previewRevision'] != null && args['previewRevision'] != revision) {
      return {'ok': false, 'status': 'CHANGED'};
    }
    return switch (method) {
      'frame' => {'ok': true, 'previewRevision': revision, 'image': Uint8List.fromList([1, 2, 3])},
      'readText' => _read(),
      'status' => {'ok': true, 'previewRevision': revision},
      'caption' => _caption(args),
      _ => {'ok': true},
    };
  }

  Map<String, Object?> _read() {
    ocr++; return {'ok': true, 'previewRevision': revision, 'text': 'Test exit sign'};
  }

  Map<String, Object?> _caption(Map<String, Object?> args) {
    captions.add(args['text'] as String);
    return {'ok': true};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('delayed ordinary camera description does not follow a lens switch', () async {
    final engine = _Camera();
    final entered = Completer<void>();
    final words = Completer<String>();
    final camera = HaleyLiveCamera(engine: engine, vision: (_, _) {
      entered.complete();
      return words.future;
    });
    final result = camera.heldAnswer(CameraRequest(CameraAsk.describe));
    await entered.future;
    engine.revision++;
    words.complete('Old lens sample');
    expect(await result, contains('preview changed'));
    expect(engine.captions, isNot(contains('Old lens sample')));
  });

  test('failed camera vision does not OCR a replacement preview', () async {
    final engine = _Camera();
    final camera = HaleyLiveCamera(engine: engine, vision: (_, _) async {
      engine.revision++;
      throw StateError('vision failed');
    });
    expect(await camera.heldAnswer(CameraRequest(CameraAsk.describe)), contains('preview changed'));
    expect(engine.ocr, 0);
  });

  test('delayed translation does not reveal the previous camera text', () async {
    final engine = _Camera();
    final camera = HaleyLiveCamera(engine: engine, translate: (_, _, _) async {
      engine.revision++;
      return 'Old sign translation';
    });
    final result = await camera.heldAnswer(CameraRequest(CameraAsk.translate, language: 'spanish'));
    expect(result, contains('preview changed'));
    expect(result, isNot(contains('Old sign translation')));
  });

  test('late barcode is not shown on a replacement preview', () async {
    final engine = _Camera();
    final camera = HaleyLiveCamera(engine: engine);
    final result = await camera.findCode((_) async {
      engine.revision++;
      return 'Old barcode sample';
    }, tries: 1);
    expect(result, contains('preview changed'));
    expect(engine.captions, isNot(contains('Old barcode sample')));
  });

  test('unchanged preview still returns text and a description', () async {
    final engine = _Camera();
    final camera = HaleyLiveCamera(engine: engine, vision: (_, _) async => 'Current view fixture');
    expect(await camera.heldAnswer(CameraRequest(CameraAsk.read)), contains('Test exit sign'));
    expect(await camera.heldAnswer(CameraRequest(CameraAsk.describe)), 'Current view fixture');
  });
}
