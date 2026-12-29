import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/main.dart';
import 'package:haley_pc/windows_model_selection.dart';
import 'package:haley_pc/windows_model_setup_panel.dart';

void main() {
  testWidgets('cancelled and failed asks keep the last local reply', (t) async {
    final backend = _RepeatingBackend();
    await t.pumpWidget(HaleyApp(localText: backend));

    Future<void> ask(String draft) async {
      await t.enterText(find.byType(TextField), draft);
      await t.tap(find.text('Ask'));
      await t.pump();
    }

    await ask('First request');
    backend.jobs.last.done.complete('First completed reply');
    await t.pumpAndSettle();

    await ask('Second request');
    expect(find.text('First completed reply'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    backend.jobs.last.done.complete('Late cancelled reply');
    await t.pumpAndSettle();
    expect(find.text('Cancelled'), findsOneWidget);
    expect(find.text('First completed reply'), findsOneWidget);
    expect(find.text('Late cancelled reply'), findsNothing);
    expect(find.text('Previous reply'), findsOneWidget);
    expect(find.text('Second request'), findsOneWidget);

    await ask('Retry request');
    backend.jobs.last.done.completeError(StateError('synthetic local failure'));
    await t.pumpAndSettle();
    expect(find.textContaining('Local model unavailable'), findsOneWidget);
    expect(find.text('First completed reply'), findsOneWidget);
    expect(find.text('Retry request'), findsOneWidget);

    await ask('Working request');
    backend.jobs.last.done.complete('New completed reply');
    await t.pumpAndSettle();
    expect(find.text('First completed reply'), findsNothing);
    expect(find.text('New completed reply'), findsOneWidget);
    expect(find.text('Previous reply'), findsNothing);
  });

  testWidgets('configured preview responds and clears without a transcript', (
    tester,
  ) async {
    final backend = _Backend();
    await tester.pumpWidget(HaleyApp(localText: backend));
    await tester.enterText(find.byType(TextField), 'Synthetic question');
    await tester.tap(find.text('Ask'));
    await tester.pump();
    expect(find.text('Working locally…'), findsOneWidget);
    expect(backend.prompt, 'Synthetic question');
    backend.job.done.complete('Synthetic response');
    await tester.pumpAndSettle();
    expect(find.text('Synthetic response'), findsOneWidget);
    expect(find.text('Synthetic question'), findsNothing);
    expect(find.text('Read aloud'), findsNothing);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Synthetic response'), findsNothing);
  });

  testWidgets('cancellation hides a late backend result', (tester) async {
    final backend = _Backend();
    await tester.pumpWidget(HaleyApp(localText: backend));
    await tester.enterText(find.byType(TextField), 'Synthetic question');
    await tester.tap(find.text('Ask'));
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Cancelled'), findsOneWidget);
    expect(backend.job.stopped, isTrue);
    final ask = find.widgetWithText(FilledButton, 'Ask');
    expect(tester.widget<FilledButton>(ask).onPressed, isNull);
    backend.job.done.complete('Late answer');
    await tester.pumpAndSettle();
    expect(find.text('Late answer'), findsNothing);
    expect(tester.widget<FilledButton>(ask).onPressed, isNotNull);
  });
  testWidgets(
    'read aloud requires a choice and waits for exact stop settlement',
    (tester) async {
      final chat = _Backend();
      final speech = _RepeatingBackend();
      final selection = WindowsModelSelection(
        read: () async => 'local fixture',
        persist: (_) async {},
        verify: (_) async => true,
      );
      await tester.pumpWidget(
        HaleyApp(
          setup: WindowsModelSetupPanel(
            selection: selection,
            pick: () async => null,
            backendFor: (_) => chat,
            speech: speech,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final ask = find.widgetWithText(FilledButton, 'Ask');
      final change = find.widgetWithText(OutlinedButton, 'Change local model');
      await tester.enterText(find.byType(TextField), 'Synthetic question');
      await tester.tap(ask);
      await tester.pump();
      final urlTail = 'a' * 4200;
      final displayed =
          '[Synthetic response](https://example.invalid/$urlTail)';
      chat.job.done.complete(displayed);
      await tester.pumpAndSettle();
      expect(speech.jobs, isEmpty);
      await tester.tap(find.text('Read aloud'));
      await tester.pumpAndSettle();
      expect(speech.input, displayed);
      expect(tester.widget<FilledButton>(ask).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(change).onPressed, isNull);
      await tester.tap(find.text('Stop reading'));
      await tester.pumpAndSettle();
      expect(speech.jobs.single.stopped, isTrue);
      expect(find.text('Stopping speech.'), findsOneWidget);
      expect(tester.widget<FilledButton>(ask).onPressed, isNull);
      speech.jobs.single.done.complete('played');
      await tester.pumpAndSettle();
      expect(find.text('Speech stopped.'), findsOneWidget);
      expect(find.text('Read aloud complete.'), findsNothing);
      expect(find.text(displayed), findsOneWidget);
      expect(tester.widget<FilledButton>(ask).onPressed, isNotNull);
      await tester.tap(find.text('Read aloud'));
      await tester.pumpAndSettle();
      expect(speech.jobs, hasLength(2));
      speech.jobs.last.done.complete('played');
      await tester.pumpAndSettle();
      expect(find.text('Read aloud complete.'), findsOneWidget);
      await tester.tap(find.text('Read aloud'));
      await tester.pumpAndSettle();
      speech.jobs.last.done.complete('speech-empty');
      await tester.pumpAndSettle();
      expect(
        find.text('There is no text to read aloud in this reply.'),
        findsOneWidget,
      );
      expect(find.text('Read aloud complete.'), findsNothing);
      expect(find.text(displayed), findsOneWidget);
      await tester.tap(find.text('Read aloud'));
      await tester.pumpAndSettle();
      speech.jobs.last.done.complete('speech-too-long');
      await tester.pumpAndSettle();
      expect(find.text('Read aloud complete.'), findsNothing);
      expect(find.text(displayed), findsOneWidget);
      expect(
        find.text(
          'This reply is too long to read aloud. The text reply is still here.',
        ),
        findsOneWidget,
      );
    },
  );
}

class _RepeatingBackend implements LocalTextBackend {
  final jobs = <_Job>[];
  String? input;

  @override
  LocalTextJob start(String prompt) {
    input = prompt;
    final job = _Job();
    jobs.add(job);
    return job;
  }
}

class _Backend implements LocalTextBackend {
  final job = _Job();
  late String prompt;

  @override
  LocalTextJob start(String prompt) {
    this.prompt = prompt;
    return job;
  }
}

class _Job implements LocalTextJob {
  final done = Completer<String>();
  bool stopped = false;

  @override
  Future<String> get answer => done.future;

  @override
  void cancel() => stopped = true;
}
