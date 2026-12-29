import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_voice_receipt.dart';

VoiceFileReceipt receipt(String value) {
  final bytes = utf8.encode(value);
  return (size: bytes.length, digest: sha256.convert(bytes).toString());
}

void main() {
  List<int> manifest({List<Map<String, Object?>>? voice}) {
    Map<String, Object> entry(String name) => {
      'path': name,
      'size': 4,
      'sha256': receipt('test').digest,
    };
    return utf8.encode(
      jsonEncode({
        'schema': 'haley-windows-voice-v1',
        'runtime': [entry('haley-local-voice.exe')],
        'voice': voice ?? [entry('Amy.onnx')],
      }),
    );
  }

  test('only the reviewed receipt bytes can become immutable pins', () {
    final bytes = manifest();
    final pin = sha256.convert(bytes).toString();
    final result = WindowsVoiceBundleReceipt.parsePinned(
      bytes,
      expectedSha256: pin,
    )!;
    expect(result.runtime['haley-local-voice.exe'], receipt('test'));
    expect(result.voice['amy.onnx'], receipt('test'));
    expect(() => result.voice.clear(), throwsUnsupportedError);
    expect(
      WindowsVoiceBundleReceipt.parsePinned([
        ...bytes,
        32,
      ], expectedSha256: pin),
      isNull,
    );
  });

  test('a matching digest does not excuse an invalid voice receipt', () {
    final duplicate = manifest(
      voice: [
        for (final path in ['amy.onnx', 'AMY.onnx'])
          {'path': path, 'size': 4, 'sha256': receipt('test').digest},
      ],
    );
    final invalid = <List<int>>[
      duplicate,
      utf8.encode('{"schema":"other","voice":[],"runtime":[]}'),
      List.filled(256 * 1024 + 1, 32),
      [0xff],
    ];
    for (final bytes in invalid) {
      expect(
        WindowsVoiceBundleReceipt.parsePinned(
          bytes,
          expectedSha256: sha256.convert(bytes).toString(),
        ),
        isNull,
      );
    }
  });

  test(
    'Stop leaves verification unaccepted and a fresh check can pass',
    () async {
      final root = await Directory.systemTemp.createTemp('haley-voice-stop-');
      addTearDown(() => root.delete(recursive: true));
      final payload = List.filled(256 * 1024, 'x').join();
      await File.fromUri(root.uri.resolve('voice.onnx')).writeAsString(payload);
      final expected = {'voice.onnx': receipt(payload)};
      var polls = 0;
      expect(
        await verifyWindowsVoiceTree(
          root,
          expected,
          isCancelled: () => ++polls >= 3,
        ),
        isFalse,
      );
      expect(polls, greaterThanOrEqualTo(3));
      expect(await verifyWindowsVoiceTree(root, expected), isTrue);
    },
  );
  test(
    'checks every asset and rejects same-size corruption and extra files',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'haley-voice-receipt-',
      );
      addTearDown(() => root.delete(recursive: true));
      final model = await File.fromUri(
        root.uri.resolve('amy.onnx'),
      ).writeAsString('test');
      final nested = File.fromUri(root.uri.resolve('espeak/lang.dat'));
      await nested.create(recursive: true);
      await nested.writeAsString('dict');
      final expected = {
        'amy.onnx': receipt('test'),
        'espeak/lang.dat': receipt('dict'),
      };
      expect(await verifyWindowsVoiceTree(root, expected), isTrue);
      await model.writeAsString('fake');
      expect(await verifyWindowsVoiceTree(root, expected), isFalse);
      await model.writeAsString('test');
      await nested.delete();
      expect(await verifyWindowsVoiceTree(root, expected), isFalse);
      await nested.writeAsString('dict');
      await File.fromUri(
        root.uri.resolve('unlisted.dll'),
      ).writeAsString('foreign');
      expect(await verifyWindowsVoiceTree(root, expected), isFalse);
    },
  );

  test(
    'refuses absolute, escaping, conflicting or case-ambiguous pins',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'haley-voice-bad-receipt-',
      );
      addTearDown(() => root.delete(recursive: true));
      final pin = receipt('test');
      for (final keys in [
        ['../amy.onnx'],
        ['aux.onnx'],
        ['COM2/model.onnx'],
        ['C:/amy.onnx'],
        ['/amy.onnx'],
        ['voice', 'voice/file'],
        ['Amy.onnx', 'amy.onnx'],
      ]) {
        expect(
          await verifyWindowsVoiceTree(root, {
            for (final key in keys) key: pin,
          }),
          isFalse,
        );
      }
    },
  );
}
