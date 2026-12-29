// Opt-in Windows UI host check. Use only the pinned synthetic QA fixture.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/local_dictation_capture_job.dart';
import 'package:haley_pc/local_text_session.dart';
import 'package:haley_pc/main.dart';
import 'package:haley_pc/windows_model_selection.dart';
import 'package:haley_pc/windows_model_setup_panel.dart';
import 'package:haley_pc/windows_recognizer_worker.dart';
import 'package:haley_pc/windows_voice_worker.dart';
import 'package:haley_pc/windows_text_preview_launcher.dart';

class _Capture implements DictationPcmCapture {
  final stream = StreamController<Uint8List>();
  bool closed = false;
  @override
  Future<Stream<Uint8List>> open() async => stream.stream;
  @override
  Future<void> close() async {
    await stream.close();
    closed = true;
  }
}

class _Chat implements LocalTextBackend {
  final prompts = <String>[];
  @override
  LocalTextJob start(String prompt) {
    prompts.add(prompt);
    return _Reply();
  }
}

class _TrackedChat implements LocalTextBackend {
  _TrackedChat(this.backend, this.prompts);
  final LocalTextBackend backend;
  final List<String> prompts;
  @override
  LocalTextJob start(String prompt) {
    prompts.add(prompt);
    return backend.start(prompt);
  }
}

class _Reply implements LocalTextJob {
  @override
  Future<String> get answer async => 'Synthetic response';
  @override
  void cancel() {}
}

void main() {
  final env = Platform.environment;
  testWidgets(
    'real local recognizer prefills but never submits the draft',
    (t) async {
      final args = [env['HALEY_ASR_QA_RUNTIME']!, env['HALEY_ASR_QA_MODEL']!];
      final pcm = (await t.runAsync(
        () => File(env['HALEY_ASR_QA_PCM']!).readAsBytes(),
      ))!;
      expect(
        sha256.convert(pcm).toString(),
        '64f4530c9bd74411326cdac8f53554e1abd0edbd5ed0f741929cdaaafdba0c89',
      );
      final worker = WindowsRecognizerWorker(
        runtime: Directory(args[0]),
        model: Directory(args[1]),
        runtimeReceipt: const {
          'haley-local-recognizer.exe': (
            size: 178688,
            digest:
                '3e2a12e724cd3163f46ece500351f70e813b65284e292b85b5f26c78914ed904',
          ),
          'sherpa-onnx-c-api.dll': (
            size: 4414976,
            digest:
                '230b03bead5ffc3502710a0d2f6bb15aefa4e7ed086a212992ce3ccc7c229ac1',
          ),
          'onnxruntime.dll': (
            size: 16036864,
            digest:
                '756c938b0f2d14c45c7ad469c6429041d7e905ee6c6ad6049aa67ce937567e97',
          ),
        },
        modelReceipt: const {
          'encoder.onnx': (
            size: 70108816,
            digest:
                '5022b2eca5b19d1bc104fcf33e26bc32604b7df553cd2e1f62e31dc7b05e9c87',
          ),
          'decoder.onnx': (
            size: 540688,
            digest:
                '780c63ee94c7cfa314211172e5d09b406c0da2beab5c40ea2f54cc95670b76a5',
          ),
          'joiner.onnx': (
            size: 259416,
            digest:
                'abd5e30f3f16fc510605c6029dba33f10e4386bd75c5bdc30cf94076864db10d',
          ),
          'tokens.txt': (
            size: 5048,
            digest:
                '49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb',
          ),
        },
        launch: WindowsVoiceWorker.installedLauncher()!,
      );
      final prompts = <String>[];
      final useRealChat = env['HALEY_ASR_QA_REAL_CHAT'] == '1';
      final check = WindowsVoiceWorker.installedLauncher()!;
      final chatPath = env['HALEY_ASR_QA_CHAT_HELPER'];
      final weightsPath = env['HALEY_ASR_QA_CHAT_WEIGHTS'];
      if (useRealChat) {
        final verified = await t.runAsync(() async {
          final helper = File(chatPath!);
          final weights = File(weightsPath!);
          return helper.isAbsolute &&
              weights.isAbsolute &&
              (await sha256.bind(helper.openRead()).first).toString() ==
                  'd7b983a4b07a378167f107319de55891c8076e73fd1e738105962f42b3155bbb' &&
              (await sha256.bind(weights.openRead()).first).toString() ==
                  '3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597';
        });
        expect(verified, isTrue);
      }
      final selected = useRealChat
          ? checkedWindowsChatBackend(
              verify: () async => (chatPath!, weightsPath!),
              launch: (executable, weights) =>
                  check(executable, weights, File(executable).parent.path),
            )
          : _Chat();
      final chat = _TrackedChat(selected, prompts);
      final asrTime = Stopwatch();
      final captures = <_Capture>[];
      var recognitions = 0;
      await t.pumpWidget(
        HaleyApp(
          setup: WindowsModelSetupPanel(
            selection: WindowsModelSelection(
              read: () async => null,
              persist: (_) async {},
              verify: (_) async => true,
            ),
            pick: () async => 'verified UI fixture',
            backendFor: (_) => chat,
            dictate: () {
              final capture = _Capture();
              captures.add(capture);
              return LocalDictationCaptureJob(
                capture: capture,
                recognize: (bytes) {
                  expect(capture.closed, isTrue);
                  expect(sha256.convert(bytes), sha256.convert(pcm));
                  recognitions++;
                  return worker.transcribe(bytes);
                },
              );
            },
          ),
        ),
      );
      await t.pumpAndSettle();

      void choose(String label) => t
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, label))
          .onPressed!();
      Future<void> until(String label) async {
        final watch = Stopwatch()..start();
        while (find.text(label).evaluate().isEmpty &&
            watch.elapsed.inSeconds < 22) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await t.pump();
        }
        expect(find.text(label), findsOneWidget);
      }

      expect(chat.prompts, isEmpty);
      await t.runAsync(() async {
        choose('Dictate');
        await until('Waiting for microphone audio.');
        choose('Finish');
        await until(
          'No microphone audio received. Check your input and try again.',
        );
        expect(captures.first.closed, isTrue);
        expect(recognitions, 0);

        choose('Dictate');
        await until('Waiting for microphone audio.');
        captures.last.stream.add(pcm);
        await until('Listening. Choose Finish when done.');
        choose('Cancel dictation');
        await until('Dictation cancelled.');
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
        expect(chat.prompts, isEmpty);

        expect(captures.last.closed, isTrue);
        expect(recognitions, 0);

        choose('Dictate');
        await until('Waiting for microphone audio.');
        captures.last.stream.add(pcm);
        await until('Listening. Choose Finish when done.');
        choose('Finish');
        await until('Finishing capture and preparing your draft.');
        final editBox = find.byType(TextField);
        expect(t.widget<TextField>(editBox).enabled, isTrue);
        t
            .widget<TextButton>(find.widgetWithText(TextButton, 'Clear'))
            .onPressed!();
        await until('Kept your edits. Dictation did not replace your draft.');
        expect(t.widget<TextField>(editBox).controller!.text, isEmpty);
        expect(recognitions, 1);
        expect(chat.prompts, isEmpty);

        choose('Dictate');
        await until('Waiting for microphone audio.');
        captures.last.stream.add(pcm);
        await until('Listening. Choose Finish when done.');
        expect(recognitions, 1);
        asrTime.start();
        choose('Finish');
        await until(
          'Review or edit what Haley heard. Choose a local model to ask Haley.',
        );
        asrTime.stop();
        expect(recognitions, 2);
      });
      final field = find.byType(TextField);
      final heard = t.widget<TextField>(field).controller!.text.toLowerCase();
      expect(heard, contains('saved the picture'));
      expect(heard, contains('pictures folder'));
      expect(chat.prompts, isEmpty);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Ask'))
            .onPressed,
        isNull,
      );
      await t.ensureVisible(find.text('Choose local model'));
      await t.tap(find.text('Choose local model'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text.toLowerCase(), heard);
      expect(chat.prompts, isEmpty);
      final edited = useRealChat
          ? 'What is 2 plus 2? Reply with only the numeral.'
          : 'Review this synthetic request instead';
      await t.enterText(field, edited);
      if (useRealChat) {
        final modelTime = Stopwatch()..start();
        await t.runAsync(() async {
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, 'Ask'))
              .onPressed!();
          await until('Response ready');
        });
        modelTime.stop();
        expect(find.text('4'), findsOneWidget);
        stdout.writeln(
          'finish_to_editable_ms=${asrTime.elapsedMilliseconds} ask_to_reply_ms=${modelTime.elapsedMilliseconds}',
        );
      } else {
        await t.tap(find.widgetWithText(FilledButton, 'Ask'));
        await t.pumpAndSettle();
        expect(find.text('Synthetic response'), findsOneWidget);
      }
      expect(prompts, [edited]);
    },
    skip: !Platform.isWindows || env['HALEY_ASR_QA_PCM'] == null,
  );
}
