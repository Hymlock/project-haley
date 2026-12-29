import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_offline_speech.dart';
import 'package:haley_pc/windows_voice_receipt.dart';

void main() {
  const digest =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  final bytes = utf8.encode(
    jsonEncode({
      'schema': 'haley-windows-voice-v1',
      'runtime': [
        {'path': 'fake.exe', 'size': 0, 'sha256': digest},
      ],
      'voice': [
        {'path': 'fake.onnx', 'size': 0, 'sha256': digest},
      ],
    }),
  );
  final receipt = WindowsVoiceBundleReceipt.parsePinned(
    bytes,
    expectedSha256: sha256.convert(bytes).toString(),
  )!;
  final fixture = (
    runtime: Directory('unused runtime'),
    assets: Directory('unused model'),
    receipt: receipt,
  );

  test('each role binds independently with no startup accesses', () {
    final playbackOnly = WindowsOfflineSpeech(
      playback: fixture,
      recognition: fixture,
      formatForSpeech: (_) => fail('format must wait for Read Aloud'),
      launch: (_, _, _) async => fail('must not launch on setup'),
    );
    expect(playbackOnly.readAloud, isNotNull);
    expect(playbackOnly.dictate, isNull);

    final recognitionOnly = WindowsOfflineSpeech(
      recognition: fixture,
      capture: () => fail('must not open input on startup'),
      formatForSpeech: (_) => fail('must not format on startup'),
      launch: (_, _, _) async => fail('must not launch on setup'),
    );
    expect(recognitionOnly.readAloud, isNull);
    expect(recognitionOnly.dictate, isNotNull);
  });

  test('explicit playback still rejects an unsupported file receipt', () async {
    var formatted = 0;
    final speech = WindowsOfflineSpeech(
      playback: fixture,
      formatForSpeech: (text) {
        formatted++;
        return text;
      },
      launch: (_, _, _) async => fail('invalid bundle must never launch'),
    );
    expect(formatted, 0);
    await expectLater(
      speech.readAloud!.start('synthetic').answer,
      throwsFormatException,
    );
    expect(formatted, 1);
  });
}
