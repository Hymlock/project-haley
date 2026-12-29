import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/windows_model_selection.dart';
import 'package:haley_pc/windows_model_setup_panel.dart';

final class _Job implements LocalTextJob {
  final done = Completer<String>();
  bool cancelled = false;
  @override
  Future<String> get answer => done.future;
  @override
  void cancel() {
    cancelled = true;
  }
}

final class _Chat implements LocalTextBackend {
  final prompts = <String>[];
  final reply = _Job();
  @override
  LocalTextJob start(String prompt) {
    prompts.add(prompt);
    return reply;
  }
}

void main() {
  testWidgets('local dictation does not require a chat model or start one', (
    t,
  ) async {
    final chat = _Chat();
    final captures = <_Job>[];
    final saved = <String>[];
    var builtBackends = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WindowsModelSetupPanel(
            selection: WindowsModelSelection(
              read: () async => null,
              persist: (path) async {
                saved.add(path);
              },
              verify: (_) async => true,
            ),
            pick: () async => 'Synthetic.gguf',
            backendFor: (_) {
              builtBackends++;
              return chat;
            },
            dictate: () {
              final job = _Job();
              captures.add(job);
              return job;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(builtBackends, 0);
    final ask = find.widgetWithText(FilledButton, 'Ask');
    final dictate = find.widgetWithText(OutlinedButton, 'Dictate');
    expect(t.widget<FilledButton>(ask).onPressed, isNull);

    await t.tap(dictate);
    await t.pump();
    final pick = find.widgetWithText(OutlinedButton, 'Choose local model');
    expect(t.widget<OutlinedButton>(pick).onPressed, isNull);
    await t.tap(find.text('Cancel dictation'));
    await t.pump();
    captures.single.done.complete('Discard this text');
    await t.pumpAndSettle();
    expect(captures.single.cancelled, isTrue);
    final edit = find.byType(EditableText);
    expect(t.widget<EditableText>(edit).controller.text, isEmpty);

    await t.tap(dictate);
    await t.pump();
    captures.last.done.complete('Synthetic transcript');
    await t.pumpAndSettle();
    expect(
      t.widget<EditableText>(edit).controller.text,
      'Synthetic transcript',
    );
    expect(chat.prompts, isEmpty);
    expect(saved, isEmpty);
    await t.tap(pick);
    await t.pumpAndSettle();
    expect(builtBackends, 1);
    expect(
      t.widget<EditableText>(edit).controller.text,
      'Synthetic transcript',
    );
    expect(chat.prompts, isEmpty);
    await t.tap(ask);
    await t.pump();
    expect(chat.prompts, ['Synthetic transcript']);
    chat.reply.done.complete('Synthetic answer');
    await t.pumpAndSettle();
  });
}
