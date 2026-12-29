import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_preview.dart';

void main() {
  testWidgets('standalone draft is copied only by an explicit action', (
    t,
  ) async {
    final values = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (m) async {
      if (m.method == 'Clipboard.setData') {
        values.add((m.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await t.pumpWidget(
      const MaterialApp(home: Scaffold(body: LocalTextPreview(backend: null))),
    );
    final copy = find.widgetWithText(OutlinedButton, 'Copy draft');
    expect(t.widget<OutlinedButton>(copy).onPressed, isNull);
    final edit = find.byType(EditableText);
    await t.enterText(edit, 'Draft for another app.\nKeep this line.');
    await t.pump();
    expect(values, isEmpty);
    await t.tap(copy);
    await t.pumpAndSettle();
    expect(values, ['Draft for another app.\nKeep this line.']);
    expect(find.text('Draft copied.'), findsOneWidget);
    expect(t.widget<EditableText>(edit).controller.text, values.single);
  });

  testWidgets(
    'clipboard refusal preserves text and is not reported as copied',
    (t) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (m) async {
        if (m.method == 'Clipboard.setData') {
          throw PlatformException(code: 'clipboard_busy');
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: LocalTextPreview(backend: null)),
        ),
      );
      final edit = find.byType(EditableText);
      await t.enterText(edit, 'Keep this');
      await t.pump();
      await t.tap(find.text('Copy draft'));
      await t.pumpAndSettle();
      expect(find.text('Could not copy the draft.'), findsOneWidget);
      expect(find.text('Draft copied.'), findsNothing);
      expect(t.widget<EditableText>(edit).controller.text, 'Keep this');
    },
  );

  testWidgets(
    'late clipboard completion cannot overwrite a newer draft status',
    (t) async {
      final done = Completer<void>();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (m) async {
        if (m.method == 'Clipboard.setData') await done.future;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: LocalTextPreview(backend: null)),
        ),
      );
      final edit = find.byType(EditableText);
      await t.enterText(edit, 'First draft');
      await t.pump();
      await t.tap(find.text('Copy draft'));
      await t.pump();
      await t.tap(find.text('Clear'));
      await t.pump();
      done.complete();
      await t.pumpAndSettle();
      expect(find.text('Draft copied.'), findsNothing);
      expect(t.widget<EditableText>(edit).controller.text, isEmpty);
    },
  );
}
