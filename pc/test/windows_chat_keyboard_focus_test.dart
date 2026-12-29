import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_preview.dart';
import 'package:haley_pc/local_text_session.dart';

final class _Job implements LocalTextJob {
  final completion = Completer<String>();
  var stops = 0;

  @override
  Future<String> get answer => completion.future;

  @override
  void cancel() => stops++;
}

final class _Backend implements LocalTextBackend {
  final jobs = <_Job>[];

  @override
  LocalTextJob start(String prompt) {
    final job = _Job();
    jobs.add(job);
    return job;
  }
}

void main() {
  testWidgets('keyboard can cancel immediately and keep editing the draft', (
    t,
  ) async {
    final backend = _Backend();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LocalTextPreview(backend: backend)),
      ),
    );
    final field = find.byType(EditableText);
    await t.enterText(field, 'Keep this question');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(backend.jobs, hasLength(1));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(backend.jobs.single.stops, 1);
    backend.jobs.single.completion.complete('discarded');
    await t.pumpAndSettle();
    final edit = t.widget<EditableText>(field);
    expect(edit.focusNode.hasFocus, isTrue);
    expect(edit.controller.text, 'Keep this question');
    expect(find.text('discarded'), findsNothing);
  });

  testWidgets('completion does not take focus from another control', (t) async {
    final backend = _Backend();
    final elsewhere = FocusNode();
    addTearDown(elsewhere.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              LocalTextPreview(backend: backend),
              TextButton(
                focusNode: elsewhere,
                onPressed: () {},
                child: const Text('Other task'),
              ),
            ],
          ),
        ),
      ),
    );
    await t.enterText(find.byType(EditableText), 'Synthetic request');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    elsewhere.requestFocus();
    await t.pump();
    expect(elsewhere.hasFocus, isTrue);
    backend.jobs.single.completion.complete('Done');
    await t.pumpAndSettle();
    expect(elsewhere.hasFocus, isTrue);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets('keyboard Ask moves to Cancel until the result is ready', (
    t,
  ) async {
    final backend = _Backend();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LocalTextPreview(backend: backend)),
      ),
    );
    await t.enterText(find.byType(EditableText), 'Open a draft');
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    final ask = t.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Ask'),
    );
    expect(ask.focusNode!.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    final cancel = t.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Cancel'),
    );
    expect(cancel.focusNode!.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(backend.jobs.single.stops, 1);
    backend.jobs.single.completion.complete('discarded');
    await t.pumpAndSettle();
    expect(
      t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
  });
}
