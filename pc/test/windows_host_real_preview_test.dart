// Opt-in host widget test, not a Release window or production launcher test.
// The second real child waits for stdin to make pre-dispatch cancellation deterministic.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/main.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';
import 'package:haley_pc/windows_text_preview_launcher.dart';

class ObservedProcess implements TextPipeProcess {
  ObservedProcess(this.process, this.holdInput);
  final Process process;
  final bool holdInput;
  final held = Completer<void>();
  late final OwnedTextProcess inner = OwnedTextProcess(process);
  final sent = Completer<void>();
  bool stopRequested = false;
  @override
  Stream<List<int>> get stdout => inner.stdout;
  @override
  Stream<List<int>> get stderr => inner.stderr;
  @override
  Future<int> get exitCode => inner.exitCode;
  @override
  Future<void> sendAndClose(Uint8List body) async {
    if (holdInput) {
      sent.complete();
      await held.future;
      return;
    }
    await inner.sendAndClose(body);
    sent.complete();
  }

  @override
  void stop() {
    stopRequested = true;
    inner.stop();
    if (holdInput) held.complete();
  }
}

void main() {
  testWidgets(
    'Windows-host preview buttons drive verified native model child',
    (t) async {
      final helper = Platform.environment['HALEY_TEST_HELPER']!;
      final model = Platform.environment['HALEY_TEST_WEIGHTS']!;
      final inputsVerified = await t.runAsync(() async {
        for (final (path, digest) in [
          (
            helper,
            '22cd9ee94bff2edc76ef01ec3c8aa33f20fa54393d857f8d3fba055539805620',
          ),
          (
            model,
            '3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597',
          ),
        ]) {
          final file = File(path);
          expect(file.isAbsolute, isTrue);
          expect((await sha256.bind(file.openRead()).first).toString(), digest);
        }
        Future<bool> verifyModel(String path) async {
          final child = await Process.start(
            helper,
            ['--verify-model', path],
            runInShell: false,
            includeParentEnvironment: false,
            environment: {'SystemRoot': Platform.environment['SystemRoot']!},
          );
          return settleWindowsModelVerifier(OwnedTextProcess(child));
        }

        expect(await verifyModel(model), isTrue);
        expect(await verifyModel('$model.haley-test-missing.gguf'), isFalse);
        return true;
      });
      expect(inputsVerified, isTrue);
      final seen = <ObservedProcess>[];
      final backend = PipeLocalTextBackend(() async {
        final process = await Process.start(
          helper,
          [model],
          workingDirectory: File(helper).parent.path,
          runInShell: false,
          includeParentEnvironment: false,
          environment: {'SystemRoot': Platform.environment['SystemRoot']!},
        );
        final child = ObservedProcess(process, seen.length == 1);
        seen.add(child);
        return child;
      });
      Future<ObservedProcess> latest(int count) async {
        final clock = Stopwatch()..start();
        while (seen.length < count && clock.elapsed.inSeconds < 8) {
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        expect(seen.length, count);
        return seen.last;
      }

      Future<void> submit(
        String prompt,
        int count, {
        bool cancel = false,
      }) async {
        await t.enterText(find.byType(TextField), prompt);
        await t.runAsync(() async {
          await t.tap(find.text('Ask'));
          final child = await latest(count);
          await child.sent.future.timeout(const Duration(seconds: 5));
          if (cancel) {
            await t.pump();
            expect(find.text('Working locally…'), findsOneWidget);
            await t.tap(find.text('Cancel'));
          }
          final code = await child.exitCode.timeout(
            const Duration(seconds: 35),
          );
          expect(child.stopRequested, cancel);
          if (cancel) {
            expect(code, isNot(0));
          } else {
            expect(code, 0);
          }
          // Wait for bounded pipe settlement and published widget state.
          final expected = cancel ? 'Cancelled' : 'Response ready';
          final clock = Stopwatch()..start();
          do {
            await Future<void>.delayed(const Duration(milliseconds: 15));
            await t.pump();
            if (find.text(expected).evaluate().isNotEmpty) return;
          } while (clock.elapsed.inSeconds < 8);
          expect(find.text(expected), findsOneWidget);
        });
        await t.pump();
      }

      try {
        await t.pumpWidget(HaleyApp(localText: backend));
        const easy = 'What is 2 plus 2? Reply with only the numeral.';
        await submit(easy, 1);
        expect(find.text('4'), findsOneWidget);
        await t.tap(find.text('Clear'));
        await t.pump();
        expect(find.text('4'), findsNothing);
        await submit(
          'List one hundred fictional names and their favorite colors.',
          2,
          cancel: true,
        );
        expect(find.byType(SelectableText), findsNothing);
        await submit(easy, 3);
        expect(find.text('4'), findsOneWidget);
        expect(seen.map((x) => x.process.pid).toSet(), hasLength(3));
      } finally {
        for (final child in seen) {
          child.process.kill();
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip:
        !Platform.isWindows ||
        Platform.environment['HALEY_RUN_REAL_MODEL_HOST_TEST'] != '1',
  );
}
