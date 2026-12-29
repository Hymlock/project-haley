import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_preview.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/main.dart';

class Backend implements LocalTextBackend {
  final job = Job();
  String? prompt;
  int requests = 0;
  @override
  LocalTextJob start(String value) {
    requests++;
    prompt = value;
    return job;
  }
}

class Job implements LocalTextJob {
  final done = Completer<String>();
  bool cancelled = false;
  @override
  Future<String> get answer => done.future;
  @override
  void cancel() {
    cancelled = true;
  }
}

void main() {
  testWidgets(
    'keyboard-only Ask and Cancel are reachable without touching the mouse',
    (t) async {
      final backend = Backend();
      await t.pumpWidget(HaleyApp(localText: backend));
      Future<void> key(LogicalKeyboardKey k) async {
        await t.sendKeyEvent(k);
        await t.pump();
      }

      await key(LogicalKeyboardKey.tab);
      final edit = t.widget<EditableText>(find.byType(EditableText));
      expect(edit.focusNode.hasFocus, isTrue);
      t.testTextInput.enterText('Synthetic question');
      await t.pump();
      await key(LogicalKeyboardKey.tab);
      await key(LogicalKeyboardKey.enter);
      expect(backend.prompt, 'Synthetic question');
      final cancel = t.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Cancel'),
      );
      expect(cancel.focusNode!.hasFocus, isTrue);
      await key(LogicalKeyboardKey.enter);
      expect(backend.job.cancelled, isTrue);
      expect(find.text('Cancelled'), findsOneWidget);
      final status = find.ancestor(
        of: find.text('Cancelled'),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      );
      expect(status, findsOneWidget);
      backend.job.done.complete('Must not publish after cancel');
      await t.pumpAndSettle();
      expect(find.text('Must not publish after cancel'), findsNothing);
    },
  );

  testWidgets(
    'controls remain reachable with doubled text at a short window size',
    (t) async {
      await t.binding.setSurfaceSize(const Size(640, 360));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final backend = Backend();
      await t.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: HaleyApp(localText: backend),
        ),
      );
      expect(t.takeException(), isNull);
      final field = find.byType(TextField);
      final scale = MediaQuery.textScalerOf(t.element(field));
      expect(scale.scale(14), 28);
      await t.ensureVisible(field);
      await t.enterText(field, 'Synthetic request');
      await t.pump();
      await t.ensureVisible(find.text('Ask'));
      await t.tap(find.text('Ask'));
      await t.pump();
      expect(backend.prompt, 'Synthetic request');
      await t.ensureVisible(find.text('Cancel'));
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(backend.job.cancelled, isTrue);
      expect(t.takeException(), isNull);
      backend.job.done.complete('Synthetic completion');
      await t.pump();
    },
  );

  testWidgets('overlong multilingual input keeps the draft and never runs', (
    t,
  ) async {
    final backend = Backend();
    await t.pumpWidget(HaleyApp(localText: backend));
    final field = find.byType(TextField);
    final tooLong = List.filled(1025, '🙂').join();
    final fits = List.filled(1024, '🙂').join();
    await t.enterText(field, tooLong);
    await t.tap(find.text('Ask'));
    await t.pumpAndSettle();
    expect(backend.prompt, isNull);
    expect(
      find.text('This request is too long. Shorten it and try again.'),
      findsOneWidget,
    );
    expect(t.widget<TextField>(field).controller?.text, tooLong);

    await t.enterText(field, fits);
    await t.tap(find.text('Ask'));
    await t.pump();
    expect(backend.prompt, fits);
    backend.job.done.complete('Synthetic completion');
    await t.pumpAndSettle();
  });

  testWidgets('Ctrl+Enter asks; Enter alone does not submit a draft', (
    t,
  ) async {
    final backend = Backend();
    await t.pumpWidget(HaleyApp(localText: backend));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    final edit = t.widget<EditableText>(find.byType(EditableText));
    expect(edit.focusNode.hasFocus, isTrue);
    t.testTextInput.enterText('Synthetic question');
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(backend.prompt, isNull);

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    expect(backend.prompt, 'Synthetic question');
    backend.job.done.complete('Synthetic answer');
    await t.pumpAndSettle();
    expect(find.text('Synthetic answer'), findsOneWidget);
  });

  testWidgets('platform action and uncommitted composition do not ask', (
    t,
  ) async {
    final backend = Backend();
    await t.pumpWidget(HaleyApp(localText: backend));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    const text = 'Synthetic draft';
    t.testTextInput.enterText(text);
    await t.testTextInput.receiveAction(TextInputAction.newline);
    await t.pump();
    expect(backend.requests, 0);

    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: 9),
        composing: TextRange(start: 0, end: 9),
      ),
    );
    await t.pump();
    final input = t.widget<EditableText>(find.byType(EditableText));
    expect(input.controller.value.isComposingRangeValid, isTrue);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(backend.requests, 0);
    await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: 9),
      ),
    );
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    expect(backend.requests, 1);
    backend.job.done.complete('Synthetic answer');
    await t.pumpAndSettle();
  });
  testWidgets('Escape cancels only the running request and keeps its draft', (
    t,
  ) async {
    final backend = Backend();
    await t.pumpWidget(HaleyApp(localText: backend));
    final field = find.byType(TextField);
    await t.enterText(field, 'Keep this request');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    expect(backend.requests, 0);
    expect(t.widget<TextField>(field).controller!.text, 'Keep this request');
    await t.tap(find.text('Ask'));
    await t.pump();
    expect(backend.requests, 1);
    // Give keyboard focus to the visible cancellation control as on Windows Tab.
    final stop = find.widgetWithText(OutlinedButton, 'Cancel');
    final focus = t
        .element(stop)
        .findAncestorWidgetOfExactType<CallbackShortcuts>();
    expect(focus, isNotNull);
    for (var i = 0; i < 8; i++) {
      if (FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<CallbackShortcuts>() !=
          null) {
        break;
      }
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(backend.job.cancelled, isTrue);
    expect(t.widget<TextField>(field).controller!.text, 'Keep this request');
    backend.job.done.complete('Stale result');
    await t.pumpAndSettle();
    expect(find.text('Stale result'), findsNothing);
  });
  testWidgets('Escape during dictation and Read Aloud targets only that job', (
    t,
  ) async {
    final chat = Backend();
    final voice = Backend();
    final capture = Job();
    await t.pumpWidget(
      HaleyApp(
        setup: LocalTextPreview(
          backend: chat,
          speech: voice,
          dictate: () => capture,
        ),
      ),
    );
    Future<void> escape() async {
      for (var i = 0; i < 10; i++) {
        if (FocusManager.instance.primaryFocus?.context
                ?.findAncestorWidgetOfExactType<CallbackShortcuts>() !=
            null) {
          break;
        }
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
    }

    await t.tap(find.text('Dictate'));
    await t.pump();
    await escape();
    expect(capture.cancelled, isTrue);
    expect(chat.requests, 0);
    expect(voice.requests, 0);
    capture.done.complete('must not fill the draft');
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await t.enterText(field, 'Synthetic request');
    await t.tap(find.text('Ask'));
    chat.job.done.complete('Offline reply');
    await t.pumpAndSettle();
    await t.tap(find.text('Read aloud'));
    await t.pump();
    expect(voice.requests, 1);
    await escape();
    expect(voice.job.cancelled, isTrue);
    expect(chat.job.cancelled, isFalse);
    voice.job.done.complete('played');
    await t.pumpAndSettle();
    expect(find.text('Speech stopped.'), findsOneWidget);
    expect(find.text('Offline reply'), findsOneWidget);
  });
}
