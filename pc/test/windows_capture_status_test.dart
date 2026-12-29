import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_dictation_capture_job.dart';
import 'package:haley_pc/local_text_preview.dart';
import 'package:haley_pc/local_text_session.dart';

final class _Capture implements DictationPcmCapture {
  final stream = StreamController<Uint8List>();
  bool closed = false;
  @override
  Future<Stream<Uint8List>> open() async => stream.stream;
  @override
  Future<void> close() async {
    closed = true;
    unawaited(stream.close());
  }
}

final class _Chat implements LocalTextBackend {
  @override
  LocalTextJob start(String prompt) => throw StateError('No implicit Ask');
}

final class _Transcript implements LocalTextJob {
  @override
  Future<String> get answer async => 'Editable synthetic words';
  @override
  void cancel() {}
}

final class _FailingCapture implements LocalTextJob {
  _FailingCapture(this.answer);

  @override
  final Future<String> answer;

  @override
  void cancel() {}
}

void main() {
  testWidgets('capture timeout tells the owner to finish sooner', (t) async {
    final result = Completer<String>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalTextPreview(
            backend: _Chat(),
            dictate: () => _FailingCapture(result.future),
          ),
        ),
      ),
    );
    await t.tap(find.text('Dictate'));
    await t.pump();
    result.completeError(const DictationCaptureTimedOut());
    await t.pumpAndSettle();
    expect(
      find.text('Dictation timed out. Try again and choose Finish sooner.'),
      findsOneWidget,
    );
    expect(find.text('Dictate'), findsOneWidget);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller?.text,
      isEmpty,
    );
  });

  testWidgets('distinguishes open, PCM, finish and empty capture', (t) async {
    final captures = <_Capture>[];
    var transcriptions = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalTextPreview(
            backend: _Chat(),
            dictate: () {
              final capture = _Capture();
              captures.add(capture);
              return LocalDictationCaptureJob(
                capture: capture,
                recognize: (_) {
                  expect(capture.closed, isTrue);
                  transcriptions++;
                  return _Transcript();
                },
              );
            },
          ),
        ),
      ),
    );
    await t.runAsync(() async {
      void choose(String label) => t
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
          .onPressed!();
      Future<void> until(String label) async {
        final watch = Stopwatch()..start();
        while (find.text(label).evaluate().isEmpty &&
            watch.elapsed.inSeconds < 3) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await t.pump();
        }
        expect(find.text(label), findsOneWidget);
      }

      choose('Dictate');
      await until('Waiting for microphone audio.');
      choose('Finish');
      await until(
        'No microphone audio received. Check your input and try again.',
      );
      expect(transcriptions, 0);
      choose('Dictate');
      await until('Waiting for microphone audio.');
      captures.last.stream.add(Uint8List(3200)..[0] = 1);
      await until('Listening. Choose Finish when done.');
      expect(transcriptions, 0);
      choose('Finish');
      await until('Editable synthetic words');
      expect(transcriptions, 1);
    });
  });
}
