import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_voice_receipt.dart';

import '../tool/check_windows_preview_bundle.dart';

void main() {
  final data = utf8.encode('synthetic');
  final digest = sha256.convert(data).toString();

  Map<String, Object> receipt([List<Map<String, Object>>? rows]) => {
    'schema': 'haley-windows-preview-bundle-v1',
    'modelWeightsBundled': false,
    'cleanMachineRuntimeTested': false,
    'signatureVerified': false,
    'installableRelease': false,
    'files':
        rows ??
        [
          for (final path in previewBundlePaths)
            {
              'path': path,
              'bytes': data.length,
              'sha256': digest.toUpperCase(),
            },
        ],
  };

  test('requires the exact paths and does not certify a signed release', () {
    expect(parsePreviewBundle(jsonEncode(receipt())), hasLength(13));
    for (final flag in [
      'modelWeightsBundled',
      'cleanMachineRuntimeTested',
      'signatureVerified',
      'installableRelease',
    ]) {
      expect(parsePreviewBundle(jsonEncode(receipt()..[flag] = true)), isNull);
    }
    for (final foreign in ['model.gguf', '../../outside.exe', 'HALEY.EXE']) {
      final rows = (receipt()['files']! as List<Map<String, Object>>);
      rows.first['path'] = foreign;
      expect(parsePreviewBundle(jsonEncode(receipt(rows))), isNull);
    }
  });

  test(
    'matches a complete preview and refuses modified or extra files',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'haley-preview-check-',
      );
      addTearDown(() => root.delete(recursive: true));
      for (final path in previewBundlePaths) {
        final file = await File.fromUri(
          root.uri.resolve(path),
        ).create(recursive: true);
        await file.writeAsBytes(data);
      }
      final parsed = parsePreviewBundle(jsonEncode(receipt()))!;
      expect(await verifyWindowsVoiceTree(root, parsed), isTrue);
      final changed = File.fromUri(root.uri.resolve('haley.exe'));
      await changed.writeAsString('different');
      expect(await verifyWindowsVoiceTree(root, parsed), isFalse);
      await changed.writeAsBytes(data);
      await File.fromUri(root.uri.resolve('foreign.gguf')).writeAsBytes(data);
      expect(await verifyWindowsVoiceTree(root, parsed), isFalse);
    },
  );
  test('voice preview requires both reviewed runtimes and no model files', () {
    List<Map<String, Object>> rows() => [
      for (final path in voicePreviewBundlePaths)
        {'path': path, 'bytes': data.length, 'sha256': digest},
    ];
    Map<String, Object> voiceReceipt(List<Map<String, Object>> files) =>
        receipt(files)..['schema'] = 'haley-windows-voice-preview-bundle-v1';
    expect(parsePreviewBundle(jsonEncode(voiceReceipt(rows()))), hasLength(20));
    expect(parsePreviewBundle(jsonEncode(receipt(rows()))), isNull);
    expect(
      parsePreviewBundle(jsonEncode(voiceReceipt(rows()..removeLast()))),
      isNull,
    );
    final wrong = rows();
    wrong.last['path'] = 'runtime/recognizer/encoder.onnx';
    expect(parsePreviewBundle(jsonEncode(voiceReceipt(wrong))), isNull);
    expect(
      parsePreviewBundle(
        jsonEncode(voiceReceipt(rows())..['signatureVerified'] = true),
      ),
      isNull,
    );
  });
  test(
    'only the separately pinned receipt can authorize the preview inventory',
    () {
      final manifest = utf8.encode(jsonEncode(receipt()));
      final pin = sha256.convert(manifest).toString();
      expect(
        parsePinnedPreviewBundle(manifest, pin.toUpperCase()),
        hasLength(13),
      );
      final replaced = utf8.encode(jsonEncode(receipt()..['new'] = true));
      expect(parsePreviewBundle(utf8.decode(replaced)), hasLength(13));
      expect(parsePinnedPreviewBundle(replaced, pin), isNull);
      expect(parsePinnedPreviewBundle(manifest, ''), isNull);
      final badUtf8 = <int>[0xff];
      expect(
        parsePinnedPreviewBundle(badUtf8, sha256.convert(badUtf8).toString()),
        isNull,
      );
      final oversized = List.filled(32769, 32);
      expect(
        parsePinnedPreviewBundle(
          oversized,
          sha256.convert(oversized).toString(),
        ),
        isNull,
      );
    },
  );
}
