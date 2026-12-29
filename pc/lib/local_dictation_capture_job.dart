import 'dart:async';
import 'dart:typed_data';

import 'local_text_session.dart';

/// One explicit session using 16 kHz signed little-endian mono PCM. Closing
/// must release the device and stop delivery. No implementation may save a file.
abstract interface class DictationPcmCapture {
  Future<Stream<Uint8List>> open();
  Future<void> close();
}

final class DictationNoAudio implements Exception {
  const DictationNoAudio();
}

final class DictationCaptureTimedOut implements Exception {
  const DictationCaptureTimedOut();
}

final class LocalDictationCaptureJob implements LocalTextJob {
  LocalDictationCaptureJob({
    required DictationPcmCapture capture,
    required LocalTextJob Function(Uint8List) recognize,
  }) {
    // The budget starts before device startup and does not get refreshed by data.
    _captureDeadline = Timer(const Duration(seconds: 12), () {
      _expired = true;
      cancel();
    });
    answer = _run(capture, recognize).whenComplete(_captureDeadline.cancel);
  }

  static const _capacity = 384000;
  late final Timer _captureDeadline;
  final _halt = Completer<void>();
  final _hasPcm = Completer<bool>();

  /// Distinguishes usable PCM arriving from merely opening the input.
  Future<bool> get hasPcm => _hasPcm.future;
  var _cancelled = false;
  var _finished = false;
  var _expired = false;
  LocalTextJob? _recognition;

  @override
  late final Future<String> answer;

  /// Keep only chunks delivered before Finish; release the device before ASR.
  void finishCapture() {
    if (_finished || _cancelled) return;
    _finished = true;
    // The deadline bounds audio capture, not teardown after Finish.
    _captureDeadline.cancel();
    if (!_halt.isCompleted) _halt.complete();
  }

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _captureDeadline.cancel();
    if (!_halt.isCompleted) _halt.complete();
    _recognition?.cancel();
  }

  Future<String> _run(
    DictationPcmCapture capture,
    LocalTextJob Function(Uint8List) recognize,
  ) async {
    final bytes = Uint8List(_capacity);
    var size = 0;
    StreamSubscription<Uint8List>? subscription;
    try {
      try {
        final stream = await capture.open();
        // Even a late-opened single-subscription stream must be listened to
        // while it closes; its producer can await the close event.
        subscription = stream.listen(
          (chunk) {
            if (_cancelled || _finished) return;
            if (chunk.length > _capacity - size) {
              cancel();
              return;
            }
            bytes.setRange(size, size + chunk.length, chunk);
            size += chunk.length;
            if (size >= 3200 && !_hasPcm.isCompleted) _hasPcm.complete(true);
          },
          onError: (Object _) => cancel(),
          onDone: () {
            if (!_finished) cancel();
          },
        );
        await _halt.future;
      } finally {
        // A capture opening during cancellation must still be closed before
        // the owning UI sees settlement. Never infer that a timeout closed it.
        try {
          await capture.close();
        } finally {
          await subscription?.cancel();
        }
      }
      if (_expired) {
        if (size == 0) throw const DictationNoAudio();
        throw const DictationCaptureTimedOut();
      }
      if (_cancelled || !_finished) {
        throw const FormatException('dictation capture incomplete');
      }
      if (size == 0) throw const DictationNoAudio();
      if (size < 3200 || size.isOdd) {
        throw const FormatException('invalid dictation capture');
      }
      final job = recognize(Uint8List.sublistView(bytes, 0, size));
      _recognition = job;
      final text = await job.answer;
      if (_cancelled) throw const FormatException('dictation cancelled');
      return text;
    } finally {
      if (!_hasPcm.isCompleted) _hasPcm.complete(false);
      bytes.fillRange(0, size, 0);
      _recognition = null;
    }
  }
}
