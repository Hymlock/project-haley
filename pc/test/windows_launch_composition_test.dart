import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/main.dart';
import 'package:haley_pc/windows_model_selection.dart';

final class _Backend implements LocalTextBackend {
  _Backend(this.answer);
  final String answer;
  final prompts = <String>[];

  @override
  LocalTextJob start(String prompt) {
    prompts.add(prompt);
    return _Job(answer);
  }
}

final class _Job implements LocalTextJob {
  _Job(String value) : answer = Future.value(value);
  @override
  final Future<String> answer;
  @override
  void cancel() {}
}

void main() {
  testWidgets(
    'normal launch shares controls without starting voice or capture',
    (t) async {
      final text = _Backend('Local result');
      final speech = _Backend('played');
      var captures = 0;
      await t.pumpWidget(
        createHaleyLaunchApp(
          [],
          enableWindowsSetup: true,
          windowsSetup: () => WindowsSetupLaunch(
            selection: WindowsModelSelection(
              read: () async => 'local-model',
              persist: (_) async =>
                  fail('setup must not rewrite the existing choice'),
              verify: (_) async => true,
            ),
            pick: () async => fail('setup must not open the picker'),
            backendFor: (_) => text,
            speech: speech,
            dictate: () {
              captures++;
              return _Job('editable draft');
            },
          ),
          developmentPreview: (_) =>
              fail('normal setup must not run development mode'),
        ),
      );
      await t.pumpAndSettle();
      expect(text.prompts, isEmpty);
      expect(speech.prompts, isEmpty);
      expect(captures, 0);
      await t.tap(find.text('Dictate'));
      await t.pumpAndSettle();
      expect(captures, 1);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'editable draft',
      );
      expect(text.prompts, isEmpty);
      await t.tap(find.text('Ask'));
      await t.pumpAndSettle();
      expect(text.prompts, ['editable draft']);
      expect(speech.prompts, isEmpty);
      await t.tap(find.text('Read aloud'));
      await t.pumpAndSettle();
      expect(speech.prompts, ['Local result']);
      expect(find.text('Read aloud complete.'), findsOneWidget);
    },
  );

  test(
    'development arguments and disabled setup never create normal adapters',
    () {
      final previewBackend = _Backend('preview');
      for (final (args, enabled) in [
        (['--local-text-preview', 'model'], true),
        (<String>[], false),
      ]) {
        final app = createHaleyLaunchApp(
          args,
          enableWindowsSetup: enabled,
          windowsSetup: () => fail('normal adapters must not be constructed'),
          developmentPreview: (actual) {
            expect(actual, same(args));
            return previewBackend;
          },
        );
        expect(app.setup, isNull);
        expect(app.localText, same(previewBackend));
      }
    },
  );
}
