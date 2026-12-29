// Opt-in normal setup widget QA with the real, silent Windows speech worker.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/main.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';
import 'package:haley_pc/windows_model_selection.dart';
import 'package:haley_pc/windows_model_setup_panel.dart';
import 'package:haley_pc/windows_voice_receipt.dart';
import 'package:haley_pc/windows_voice_worker.dart';

const _silentHelperDigest =
    '707b83ceb337a8ffb68f2a695f264e8cf8d2115521d7293999998fb23c24353c';
const _formatted =
    '**Ready.** [Notes](https://example.invalid/notes) are saved.';
const _retry = '**Done.** Draft complete.';

class _Chat implements LocalTextBackend {
  @override
  LocalTextJob start(String prompt) =>
      _Reply(prompt == 'First' ? _formatted : _retry);
}

class _Reply implements LocalTextJob {
  _Reply(this.text);
  final String text;
  @override
  Future<String> get answer async => text;
  @override
  void cancel() {}
}

class _Observed implements TextPipeProcess {
  _Observed(this.inner);
  final TextPipeProcess inner;
  final rendering = Completer<void>();
  var stopped = false;

  @override
  Future<int> get exitCode => inner.exitCode;

  @override
  Stream<List<int>> get stderr => inner.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map((line) {
        if (line == 'qa-rendering' && !rendering.isCompleted) {
          rendering.complete();
        }
        return const <int>[];
      });

  @override
  Stream<List<int>> get stdout => inner.stdout;

  @override
  Future<void> sendAndClose(Uint8List body) => inner.sendAndClose(body);

  @override
  void stop() {
    stopped = true;
    inner.stop();
  }
}

void main() {
  final enabled =
      Platform.isWindows &&
      Platform.environment['HALEY_TEST_VOICE_RECEIPT'] != null;
  testWidgets(
    'normal setup screen can read, stop, and retry a real Amy voice',
    (t) async {
      final env = Platform.environment;
      final pins = await t.runAsync(
        () async =>
            jsonDecode(
                  await File(env['HALEY_TEST_VOICE_RECEIPT']!).readAsString(),
                )
                as Map,
      );
      Map<String, VoiceFileReceipt> readPins(String name) => {
        for (final row in (pins![name] as Map).entries)
          row.key as String: (
            size: row.value['size'] as int,
            digest: row.value['sha256'] as String,
          ),
      };
      final runtime = readPins('runtime');
      // Deliberately refuse a normal/audible worker even if passed via a receipt.
      expect(runtime['haley-local-voice.exe']!.digest, _silentHelperDigest);
      final seen = <_Observed>[];
      final spoken = <String>[];
      final launcher = WindowsVoiceWorker.installedLauncher()!;
      final worker = WindowsVoiceWorker(
        runtime: Directory(env['HALEY_TEST_VOICE_RUNTIME']!),
        voice: Directory(env['HALEY_TEST_VOICE_ASSETS']!),
        runtimeReceipt: runtime,
        voiceReceipt: readPins('voice'),
        formatForSpeech: (displayed) {
          final words = qaFormat(displayed);
          spoken.add(words);
          return words;
        },
        launch: (executable, assets, directory) async {
          final child = _Observed(
            await launcher(executable, assets, directory),
          );
          seen.add(child);
          return child;
        },
      );
      await t.pumpWidget(
        HaleyApp(
          setup: WindowsModelSetupPanel(
            selection: WindowsModelSelection(
              read: () async => 'verified fixture path',
              persist: (_) async {},
              verify: (_) async => true,
            ),
            pick: () async => null,
            backendFor: (_) => _Chat(),
            speech: worker,
          ),
        ),
      );
      await t.pumpAndSettle();
      Future<void> ask(String text) async {
        await t.enterText(find.byType(TextField), text);
        await t.tap(find.text('Ask'));
        await t.pumpAndSettle();
      }

      Future<void> waitFor(bool Function() predicate) async {
        final clock = Stopwatch()..start();
        while (!predicate() && clock.elapsed.inSeconds < 20) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await t.pump();
        }
        expect(predicate(), isTrue, reason: "Speech stage did not settle");
      }

      await t.runAsync(() async {
        expect(
          await verifyWindowsVoiceTree(
            Directory(env['HALEY_TEST_VOICE_RUNTIME']!),
            runtime,
          ).timeout(const Duration(seconds: 10)),
          isTrue,
        );
        expect(
          await verifyWindowsVoiceTree(
            Directory(env['HALEY_TEST_VOICE_ASSETS']!),
            readPins('voice'),
          ).timeout(const Duration(seconds: 10)),
          isTrue,
        );
      });
      await ask('First');
      expect(find.text(_formatted), findsOneWidget);
      expect(seen, isEmpty);
      await t.runAsync(() async {
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Read aloud'),
            )
            .onPressed!();
        await waitFor(
          () => seen.isNotEmpty && seen.first.rendering.isCompleted,
        );
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Stop reading'),
            )
            .onPressed!();
        await waitFor(() => find.text('Speech stopped.').evaluate().isNotEmpty);
        expect(seen.first.stopped, isTrue);
        expect(await seen.first.exitCode, isNot(0));
        expect(find.text('Read aloud complete.'), findsNothing);
      });
      await t.pumpAndSettle();
      expect(find.text(_formatted), findsOneWidget);
      await ask('Second');
      expect(find.text(_retry), findsOneWidget);
      await t.runAsync(() async {
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Read aloud'),
            )
            .onPressed!();
        await waitFor(
          () => find.text('Read aloud complete.').evaluate().isNotEmpty,
        );
        expect(seen, hasLength(2));
        expect(await seen.last.exitCode, 0);
      });
      expect(spoken, ['Ready. Notes are saved.', 'Done. Draft complete.']);
    },
    skip: !enabled,
  );
}

// A fixture adapter only, never a Windows-specific product formatter.
String qaFormat(String displayed) => switch (displayed) {
  _formatted => 'Ready. Notes are saved.',
  _retry => 'Done. Draft complete.',
  _ => throw StateError('Unexpected fixture text'),
};
