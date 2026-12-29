import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_dictation_capture_job.dart';
import 'package:haley_pc/local_text_session.dart';

final class _Capture implements DictationPcmCapture {
  final stream = StreamController<Uint8List>();
  final opening = Completer<void>();
  final closeEntered = Completer<void>();
  final closed = Completer<void>();
  @override
  Future<Stream<Uint8List>> open() async {
    await opening.future;
    return stream.stream;
  }

  @override
  Future<void> close() async {
    closeEntered.complete();
    await closed.future;
  }
}

final class _Reply implements LocalTextJob {
  _Reply(this.answer);
  @override
  final Future<String> answer;
  @override
  void cancel() {}
}

Future<void> turn() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'opening the device without PCM is distinct from no recognized speech',
    () async {
      final capture = _Capture();
      final job = LocalDictationCaptureJob(
        capture: capture,
        recognize: (_) {
          fail('No PCM should reach recognition');
        },
      );
      final noAudio = expectLater(job.answer, throwsA(isA<DictationNoAudio>()));
      capture.opening.complete();
      await turn();
      job.finishCapture();
      await capture.closeEntered.future;
      capture.closed.complete();
      await noAudio;
      await capture.stream.close();
    },
  );

  test(
    'finish releases capture before recognition; late audio is discarded',
    () async {
      final capture = _Capture();
      var transcribed = false;
      final job = LocalDictationCaptureJob(
        capture: capture,
        recognize: (pcm) {
          expect(capture.closed.isCompleted, isTrue);
          expect(pcm.length, 3200);
          expect(pcm.first, 7);
          transcribed = true;
          return _Reply(Future.value('fixture transcript'));
        },
      );
      capture.opening.complete();
      await turn();
      capture.stream.add(Uint8List(3200)..[0] = 7);
      await turn();
      job.finishCapture();
      await capture.closeEntered.future;
      capture.stream.add(Uint8List(3200));
      await turn();
      expect(transcribed, isFalse);
      capture.closed.complete();
      expect(await job.answer, 'fixture transcript');
      await capture.stream.close();
    },
  );

  test(
    'cancel during open or over-cap audio never starts recognition',
    () async {
      for (final overflow in [false, true]) {
        final capture = _Capture();
        final job = LocalDictationCaptureJob(
          capture: capture,
          recognize: (_) {
            fail('Cancelled or overflowing audio was submitted');
          },
        );
        final failed = expectLater(job.answer, throwsFormatException);
        if (!overflow) job.cancel();
        capture.opening.complete();
        if (overflow) {
          await turn();
          capture.stream.add(Uint8List(384002));
        }
        await capture.closeEntered.future;
        capture.closed.complete();
        await failed;
        unawaited(capture.stream.close());
      }
    },
  );
  test('Finish before deadline keeps audio during slow teardown', () async {
    final capture = _Capture();
    final clock = _CaptureClock();
    final job = clock.start(capture, (pcm) {
      expect(capture.closed.isCompleted, isTrue);
      expect(pcm.length, 3200);
      return _Reply(Future.value('fixture transcript'));
    });
    final result = expectLater(job.answer, completion('fixture transcript'));
    capture.opening.complete();
    await turn();
    capture.stream.add(Uint8List(3200));
    expect(await job.hasPcm, isTrue);
    job.finishCapture();
    await capture.closeEntered.future;
    expect(clock.expire(), isFalse);
    capture.closed.complete();
    await result;
    await capture.stream.close();
  });

  test('timeout with PCM discards it and waits for teardown', () async {
    final capture = _Capture();
    final clock = _CaptureClock();
    final job = clock.start(
      capture,
      (_) => fail('Timed-out audio reached recognition'),
    );
    final result = expectLater(
      job.answer,
      throwsA(isA<DictationCaptureTimedOut>()),
    );
    capture.opening.complete();
    await turn();
    capture.stream.add(Uint8List(3200));
    expect(await job.hasPcm, isTrue);
    expect(clock.expire(), isTrue);
    await capture.closeEntered.future;
    job.finishCapture();
    capture.closed.complete();
    await result;
    await capture.stream.close();
  });
}

/// Advance just the capture deadline while letting real stream events settle.
final class _CaptureClock {
  late Timer _timer;
  late void Function() _callback;

  LocalDictationCaptureJob start(
    DictationPcmCapture capture,
    LocalTextJob Function(Uint8List) recognize,
  ) => runZoned(
    () => LocalDictationCaptureJob(capture: capture, recognize: recognize),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        if (duration != const Duration(seconds: 12)) {
          return parent.createTimer(zone, duration, callback);
        }
        _callback = callback;
        return _timer = parent.createTimer(
          zone,
          const Duration(days: 1),
          callback,
        );
      },
    ),
  );

  bool expire() {
    if (!_timer.isActive) return false;
    _timer.cancel();
    _callback();
    return true;
  }
}
