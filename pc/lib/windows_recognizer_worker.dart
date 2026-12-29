import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'local_text_session.dart';
import 'pipe_local_text_backend.dart';
import 'windows_voice_receipt.dart';
import 'windows_voice_worker.dart';

/// Local recognition candidate. Does not open a microphone, save a transcript,
/// or treat recognized text as an instruction. Supply independently trusted
/// receipts and installation-owned runtime files, not paths from a transcript.
final class WindowsRecognizerWorker {
  WindowsRecognizerWorker({
    required Directory runtime,
    required Directory model,
    required Map<String, VoiceFileReceipt> runtimeReceipt,
    required Map<String, VoiceFileReceipt> modelReceipt,
    required VoiceChildLauncher launch,
  }) {
    final expectedRuntime = Map<String, VoiceFileReceipt>.unmodifiable(
      runtimeReceipt,
    );
    final expectedModel = Map<String, VoiceFileReceipt>.unmodifiable(
      modelReceipt,
    );
    _pipe = PipeLocalTextBackend.afterVerification((isCancelled) async {
      if (expectedRuntime.length != _runtimeNames.length ||
          !_runtimeNames.every(expectedRuntime.containsKey) ||
          expectedModel.length != _modelNames.length ||
          !_modelNames.every(expectedModel.containsKey) ||
          !await verifyWindowsVoiceTree(
            runtime,
            expectedRuntime,
            isCancelled: isCancelled,
          ) ||
          !await verifyWindowsVoiceTree(
            model,
            expectedModel,
            isCancelled: isCancelled,
          )) {
        throw const FormatException('offline recognizer files unavailable');
      }
      final folder = await runtime.resolveSymbolicLinks();
      final outsideModel = await model.resolveSymbolicLinks();
      return () => launch(
        '$folder${Platform.pathSeparator}$_helper',
        outsideModel,
        folder,
      );
    });
  }

  static const _helper = 'haley-local-recognizer.exe';
  static const _runtimeNames = {
    _helper,
    'sherpa-onnx-c-api.dll',
    'onnxruntime.dll',
  };
  static const _modelNames = {
    'encoder.onnx',
    'decoder.onnx',
    'joiner.onnx',
    'tokens.txt',
  };
  late final PipeLocalTextBackend _pipe;

  /// Only one recognition job may run or settle per worker.
  bool _busy = false;

  LocalTextJob transcribe(Uint8List pcm) {
    if (_busy) throw StateError('Previous recognition is still settling');
    final child = _pipe.startPcm16(pcm);
    _busy = true;
    return _RecognitionJob(child, () => _busy = false);
  }
}

final class _RecognitionJob implements LocalTextJob {
  _RecognitionJob(this._child, void Function() settled) {
    final limit = Timer(const Duration(seconds: 20), cancel);
    answer = _child.answer
        .then((value) {
          if (_cancelled ||
              !value.endsWith('\n') ||
              value.length > 4097 ||
              value
                  .substring(0, value.length - 1)
                  .codeUnits
                  .any((c) => c < 32)) {
            throw const FormatException('invalid offline transcript');
          }
          return value.trim();
        })
        .whenComplete(() {
          limit.cancel();
          settled();
        });
  }

  final LocalTextJob _child;
  var _cancelled = false;
  @override
  late final Future<String> answer;

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _child.cancel();
  }
}
