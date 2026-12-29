import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_preview.dart';
import 'package:haley_pc/local_text_session.dart';

class _Job implements LocalTextJob {
  final result = Completer<String>();
  @override
  Future<String> get answer => result.future;
  @override
  void cancel() {}
}

class _Chat implements LocalTextBackend {
  final prompts = <String>[];
  final job = _Job();
  @override
  LocalTextJob start(String prompt) {
    prompts.add(prompt);
    return job;
  }
}

void main() {
  testWidgets(
    'a reply never erases a replacement draft in the shared controller',
    (t) async {
      final draft = TextEditingController(text: 'First request');
      addTearDown(draft.dispose);
      final chat = _Chat();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocalTextPreview(backend: chat, draftController: draft),
          ),
        ),
      );
      await t.tap(find.text('Ask'));
      await t.pump();
      expect(chat.prompts, ['First request']);
      draft.text = 'New unsent draft';
      chat.job.result.complete('First local reply');
      await t.pumpAndSettle();
      expect(find.text('First local reply'), findsOneWidget);
      expect(draft.text, 'New unsent draft');
      expect(chat.prompts, ['First request']);
    },
  );

  testWidgets('pressing Ask does not submit an uncommitted IME draft', (
    t,
  ) async {
    final draft = TextEditingController.fromValue(
      const TextEditingValue(
        text: 'Draft in progress',
        selection: TextSelection.collapsed(offset: 17),
        composing: TextRange(start: 0, end: 17),
      ),
    );
    addTearDown(draft.dispose);
    final chat = _Chat();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalTextPreview(backend: chat, draftController: draft),
        ),
      ),
    );
    final ask = find.widgetWithText(FilledButton, 'Ask');
    t.widget<FilledButton>(ask).onPressed?.call();
    await t.pump();
    if (chat.prompts.isNotEmpty) {
      chat.job.result.complete('Unexpected answer');
      await t.pumpAndSettle();
    }
    expect(chat.prompts, isEmpty);
    expect(draft.text, 'Draft in progress');
    draft.value = draft.value.copyWith(composing: TextRange.empty);
    await t.tap(ask);
    await t.pump();
    expect(chat.prompts, ['Draft in progress']);
    chat.job.result.complete('Accepted once committed');
    await t.pumpAndSettle();
    expect(draft.text, isEmpty);
    expect(find.text('Accepted once committed'), findsOneWidget);
  });
}
