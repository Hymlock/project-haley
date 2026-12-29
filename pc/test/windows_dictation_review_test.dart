import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_dictation_capture_job.dart';
import 'package:haley_pc/local_text_preview.dart';
import 'package:haley_pc/local_text_session.dart';

final class _Capture implements DictationPcmCapture {
  final stream = StreamController<Uint8List>();

  @override
  Future<Stream<Uint8List>> open() async => stream.stream;

  @override
  Future<void> close() async => stream.close();
}

final class _Chat implements LocalTextBackend {
  final prompts = <String>[];
  @override
  LocalTextJob start(String prompt) {
    prompts.add(prompt);
    return _Job()..done.complete('Reply');
  }
}

final class _Job implements LocalTextJob {
  final done = Completer<String>();
  bool stopped = false;
  @override
  Future<String> get answer => done.future;
  @override
  void cancel() => stopped = true;
}

void main() {
  testWidgets('late successful dictation cannot overwrite an edited draft', (
    t,
  ) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    final chat = _Chat();
    final job = _Job();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalTextPreview(
            backend: chat,
            draftController: input,
            dictate: () => job,
          ),
        ),
      ),
    );
    await t.tap(find.text('Dictate'));
    await t.pump();
    // Programmatic edits (including an edit back to empty) bypass onChanged.
    input.text = 'An edit arrived while the worker was busy';
    input.clear();
    job.done.complete('Stale success');
    await t.pumpAndSettle();
    expect(input.text, isEmpty);
    expect(find.text('Stale success'), findsNothing);
    expect(chat.prompts, isEmpty);
    expect(find.textContaining('Kept your edits.'), findsOneWidget);
  });

  testWidgets('late successful recognition preserves edits and Clear', (
    t,
  ) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    final chat = _Chat();
    final jobs = <_Job>[];
    final captures = <_Capture>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalTextPreview(
            backend: chat,
            draftController: input,
            dictate: () {
              final capture = _Capture();
              captures.add(capture);
              return LocalDictationCaptureJob(
                capture: capture,
                recognize: (_) {
                  final job = _Job();
                  jobs.add(job);
                  return job;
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
      Future<void> until(bool Function() condition) async {
        for (var i = 0; i < 100 && !condition(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await t.pump();
        }
        expect(condition(), isTrue);
      }

      for (final clear in [true, false]) {
        choose('Dictate');
        await t.pump();
        captures.last.stream.add(Uint8List(3200));
        await until(
          () => find.textContaining('Listening.').evaluate().isNotEmpty,
        );
        choose('Finish');
        await until(() => jobs.length == captures.length);
        final field = find.byType(TextField);
        expect(t.widget<TextField>(field).enabled, isTrue);
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, 'Ask'))
              .onPressed,
          isNull,
        );
        const correction = TextEditingValue(
          text: 'Correction',
          selection: TextSelection(baseOffset: 1, extentOffset: 4),
          composing: TextRange(start: 0, end: 4),
        );
        if (clear) {
          // Even clearing an already empty field must reject late recognition.
          t
              .widget<TextButton>(find.widgetWithText(TextButton, 'Clear'))
              .onPressed!();
        } else {
          await t.showKeyboard(field);
          t.testTextInput.updateEditingValue(correction);
          await t.pump();
          expect(input.value, correction);
        }
        jobs.last.done.complete('Stale success');
        await until(
          () => find
              .textContaining('Dictation did not replace')
              .evaluate()
              .isNotEmpty,
        );
        if (clear) {
          expect(input.text, isEmpty);
        } else {
          expect(input.value, correction);
        }
        expect(chat.prompts, isEmpty);
      }
    });
  });

  testWidgets(
    'dictation only fills an editable draft after explicit activation',
    (t) async {
      final chat = _Chat();
      final jobs = <_Job>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalTextPreview(
              backend: chat,
              dictate: () {
                final job = _Job();
                jobs.add(job);
                return job;
              },
            ),
          ),
        ),
      );
      expect(jobs, isEmpty);
      final field = find.byType(TextField);
      final ask = find.widgetWithText(FilledButton, 'Ask');
      await t.enterText(field, 'Keep my draft');
      await t.tap(find.text('Dictate'));
      await t.pump();
      expect(jobs, isEmpty);
      expect(find.text('Keep my draft'), findsOneWidget);
      await t.tap(find.text('Clear'));
      await t.tap(find.text('Dictate'));
      await t.pump();
      await t.tap(find.text('Cancel dictation'));
      await t.pump();
      expect(jobs.single.stopped, isTrue);
      expect(t.widget<FilledButton>(ask).onPressed, isNull);
      jobs.single.done.complete('Stale transcript');
      await t.pumpAndSettle();
      expect(find.text('Stale transcript'), findsNothing);

      await t.tap(find.text('Dictate'));
      await t.pump();
      jobs.last.done.complete('Open the calendar');
      await t.pumpAndSettle();
      expect(find.text('Open the calendar'), findsOneWidget);
      expect(chat.prompts, isEmpty);
      await t.enterText(field, 'Tell me what day it is');
      await t.tap(ask);
      await t.pumpAndSettle();
      expect(chat.prompts, ['Tell me what day it is']);
    },
  );
}
