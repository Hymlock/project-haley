import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/pipe_local_text_backend.dart';
import 'package:haley_pc/windows_voice_receipt.dart';
import 'package:haley_pc/windows_voice_worker.dart';

class _Child implements TextPipeProcess {
  String? input;

  @override
  Future<int> get exitCode async => 0;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode('played\n'));
  @override
  Future<void> sendAndClose(Uint8List body) async => input = utf8.decode(body);
  @override
  void stop() {}
}

Future<Map<String, VoiceFileReceipt>> seed(
  Directory root,
  Iterable<String> names,
) async {
  final receipt = <String, VoiceFileReceipt>{};
  for (final name in names) {
    final bytes = utf8.encode('synthetic $name');
    final file = await File.fromUri(
      root.uri.resolve(name),
    ).create(recursive: true);
    await file.writeAsBytes(bytes);
    receipt[name] = (
      size: bytes.length,
      digest: sha256.convert(bytes).toString(),
    );
  }
  return receipt;
}

void main() {
  test(
    'verified worker sends formatted text only to stdin and rechecks assets',
    () async {
      final root = await Directory.systemTemp.createTemp('haley-worker-');
      addTearDown(() => root.delete(recursive: true));
      final runtime = await Directory.fromUri(
        root.uri.resolve('runtime/'),
      ).create();
      final voice = await Directory.fromUri(
        root.uri.resolve('voice/'),
      ).create();
      final runtimeReceipt = await seed(runtime, [
        'haley-local-voice.exe',
        'sherpa-onnx-c-api.dll',
        'onnxruntime.dll',
      ]);
      final voiceReceipt = await seed(voice, [
        'en_US-amy-medium.onnx',
        'tokens.txt',
        'espeak-ng-data/fixture',
      ]);
      final child = _Child();
      var starts = 0;
      final worker = WindowsVoiceWorker(
        runtime: runtime,
        voice: voice,
        runtimeReceipt: runtimeReceipt,
        voiceReceipt: voiceReceipt,
        formatForSpeech: (displayed) {
          if (displayed == 'over-budget') return '界' * 1366;
          if (displayed == 'no-spoken-text') return '  \n ';
          expect(
            displayed.startsWith(
              '**Synthetic** [reply](https://example.invalid)',
            ),
            isTrue,
          );
          return 'Synthetic reply';
        },
        launch: (executable, localVoiceDirectory, workingDirectory) async {
          expect(
            File(executable).uri.pathSegments.last,
            'haley-local-voice.exe',
          );
          expect(localVoiceDirectory, await voice.resolveSymbolicLinks());
          expect(workingDirectory, await runtime.resolveSymbolicLinks());
          starts++;
          return child;
        },
      );
      const input = '**Synthetic** [reply](https://example.invalid)';
      expect(await worker.start(input + (' ' * 4096)).answer, 'played\n');
      expect(child.input, 'Synthetic reply');
      expect(starts, 1);
      expect(await worker.start('over-budget').answer, 'speech-too-long');
      expect(starts, 1);
      expect(await worker.start('no-spoken-text').answer, 'speech-empty');
      expect(starts, 1);
      List<Map<String, Object>> rows(Map<String, VoiceFileReceipt> pins) => [
        for (final entry in pins.entries)
          {
            'path': entry.key,
            'size': entry.value.size,
            'sha256': entry.value.digest,
          },
      ];
      final manifest = utf8.encode(
        jsonEncode({
          'schema': 'haley-windows-voice-v1',
          'runtime': rows(runtimeReceipt),
          'voice': rows(voiceReceipt),
        }),
      );
      final pinned = WindowsVoiceBundleReceipt.parsePinned(
        manifest,
        expectedSha256: sha256.convert(manifest).toString(),
      )!;
      expect(pinned.voice.containsKey('en_us-amy-medium.onnx'), isTrue);
      final typedWorker = WindowsVoiceWorker(
        runtime: runtime,
        voice: voice,
        runtimeReceipt: pinned.runtime,
        voiceReceipt: pinned.voice,
        formatForSpeech: (text) => text,
        launch: (_, _, _) async => _Child(),
      );
      expect(await typedWorker.start('Typed manifest').answer, 'played\n');
      final tokens = File.fromUri(voice.uri.resolve('tokens.txt'));
      final bytes = await tokens.readAsBytes();
      bytes[0] ^= 1;
      await tokens.writeAsBytes(bytes);
      voiceReceipt['tokens.txt'] = (
        size: bytes.length,
        digest: sha256.convert(bytes).toString(),
      );
      await expectLater(worker.start(input).answer, throwsFormatException);
      expect(starts, 1);
    },
  );
}
