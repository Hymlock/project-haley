import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/windows_model_selection.dart';
import 'package:haley_pc/windows_model_setup_panel.dart';

class _UnusedBackend implements LocalTextBackend {
  @override
  LocalTextJob start(String prompt) => throw StateError('Unexpected inference');
}

void main() {
  for (final waitForVerification in [false, true]) {
    testWidgets(
      'a popped model panel leaves saved selection intact ($waitForVerification)',
      (t) async {
        final picked = Completer<String?>();
        final verified = Completer<bool>();
        var saved = 'current.gguf';
        var checks = 0;
        final selection = WindowsModelSelection(
          read: () async => saved,
          persist: (path) async {
            saved = path;
          },
          verify: (path) {
            if (path == 'current.gguf') return Future.value(true);
            checks++;
            return verified.future;
          },
        );
        await t.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        body: WindowsModelSetupPanel(
                          selection: selection,
                          pick: () => picked.future,
                          backendFor: (_) => _UnusedBackend(),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('Models'),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Models'));
        await t.pumpAndSettle();
        await t.tap(find.text('Change local model'));
        if (waitForVerification) {
          picked.complete('replacement.gguf');
          await t.pumpAndSettle();
          expect(checks, 1);
        }
        await t.binding.handlePopRoute();
        if (!waitForVerification) picked.complete('replacement.gguf');
        verified.complete(true);
        await t.pumpAndSettle();
        expect(checks, waitForVerification ? 1 : 0);
        expect(saved, 'current.gguf');
        expect(selection.verifiedPath, 'current.gguf');
        expect(find.text('Models'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
