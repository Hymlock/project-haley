import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';
import 'package:haley_pc/windows_recognizer_worker.dart';

import 'windows_voice_worker_test.dart' show seed;

class _Child implements TextPipeProcess {
  final sent = Completer<Uint8List>();
  final exit = Completer<int>();
  final output = StreamController<List<int>>();
  var stops = 0;

  @override
  Future<int> get exitCode => exit.future;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Stream<List<int>> get stdout => output.stream;
  @override
  Future<void> sendAndClose(Uint8List body) async =>
      sent.complete(Uint8List.fromList(body));
  @override
  void stop() => stops++;

  void finish(String text) {
    output.add(utf8.encode(text));
    unawaited(output.close());
    exit.complete(0);
  }
}

void main() {
  test(
    'checks exact local assets and owns a bounded private audio job',
    () async {
      final root = await Directory.systemTemp.createTemp('haley-asr-');
      addTearDown(() => root.delete(recursive: true));
      final runtime = await Directory.fromUri(
        root.uri.resolve('runtime/'),
      ).create();
      final model = await Directory.fromUri(
        root.uri.resolve('model/'),
      ).create();
      final runtimeReceipt = await seed(runtime, [
        'haley-local-recognizer.exe',
        'sherpa-onnx-c-api.dll',
        'onnxruntime.dll',
      ]);
      final modelReceipt = await seed(model, [
        'encoder.onnx',
        'decoder.onnx',
        'joiner.onnx',
        'tokens.txt',
      ]);
      final children = <_Child>[];
      final launched = StreamController<_Child>.broadcast();
      addTearDown(launched.close);
      final worker = WindowsRecognizerWorker(
        runtime: runtime,
        model: model,
        runtimeReceipt: runtimeReceipt,
        modelReceipt: modelReceipt,
        launch: (executable, outside, directory) async {
          expect(
            File(executable).uri.pathSegments.last,
            'haley-local-recognizer.exe',
          );
          expect(outside, await model.resolveSymbolicLinks());
          expect(directory, await runtime.resolveSymbolicLinks());
          final child = _Child();
          children.add(child);
          launched.add(child);
          return child;
        },
      );
      expect(() => worker.transcribe(Uint8List(3201)), throwsFormatException);
      expect(() => worker.transcribe(Uint8List(384002)), throwsFormatException);
      final pcm = Uint8List(3200)..[0] = 42;
      final starting = launched.stream.first;
      final first = worker.transcribe(pcm);
      final pendingCancel = expectLater(first.answer, throwsFormatException);
      pcm[0] = 0;
      final active = await starting;
      expect((await active.sent.future).first, 42);
      first.cancel();
      expect(active.stops, 1);
      expect(() => worker.transcribe(pcm), throwsStateError);
      active.finish('late output\n');
      await pendingCancel;

      final next = launched.stream.first;
      final quiet = worker.transcribe(pcm);
      final quietChild = await next;
      quietChild.finish('\n');
      expect(await quiet.answer, isEmpty);

      final other = launched.stream.first;
      final malformed = worker.transcribe(pcm);
      final rejected = expectLater(malformed.answer, throwsFormatException);
      final badChild = await other;
      badChild.finish('first\nsecond\n');
      await rejected;

      final modelFile = File.fromUri(model.uri.resolve('tokens.txt'));
      final bytes = await modelFile.readAsBytes();
      bytes[0] ^= 1;
      await modelFile.writeAsBytes(bytes);
      await expectLater(worker.transcribe(pcm).answer, throwsFormatException);
      expect(children, hasLength(3));
    },
  );
}
