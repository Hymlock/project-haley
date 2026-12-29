import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_text_document_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/haley-text-picker');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final picker = WindowsTextDocumentPicker(channel: channel);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'snapshot shape matches the shared workspace and no path is supplied',
    () async {
      final bytes = Uint8List.fromList(utf8.encode('North,12\nÉast,9\n'));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pickTextDocument');
        expect(call.arguments, isNull);
        return {'name': 'Revenue.CSV', 'bytes': bytes};
      });
      final first = await picker.pick();
      final second = await picker.pick();
      expect(first['status'], 'OK');
      expect(first['kind'], 'text/csv');
      expect(first['name'], 'Revenue.CSV');
      expect(first['sha256'], sha256.convert(bytes).toString());
      expect(first['captureId'], isNot(second['captureId']));
      expect(first['text'], 'North,12\nÉast,9\n');
    },
  );

  test('cancel, size limit and unsupported bytes remain distinct', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect((await picker.pick())['status'], 'CANCELLED');
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'document_too_large');
    });
    expect((await picker.pick())['status'], 'LIMIT');
    messenger.setMockMethodCallHandler(channel, (_) async {
      return {
        'name': 'File.txt',
        'bytes': Uint8List.fromList([255]),
      };
    });
    expect((await picker.pick())['status'], 'NOT_DOCUMENT');
  });

  test(
    'UTF-8 BOM is removed, but the original bytes are fingerprinted',
    () async {
      final bytes = Uint8List.fromList([
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode('A,9\r\n'),
      ]);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'name': 'Export.csv', 'bytes': bytes},
      );
      final snapshot = await picker.pick();
      expect(snapshot['text'], 'A,9\r\n');
      expect(snapshot['sha256'], sha256.convert(bytes).toString());
    },
  );

  for (final little in [true, false]) {
    test('Windows UTF-16 CSV with BOM, little-endian=$little', () async {
      const original = 'Area,Sales\r\n"Qu\u00e9bec \u{1f4ca}",12\r\n';
      final bytes = Uint8List.fromList([
        if (little) ...[0xff, 0xfe] else ...[0xfe, 0xff],
        for (final unit in original.codeUnits)
          if (little) ...[
            unit & 255,
            unit >> 8,
          ] else ...[
            unit >> 8,
            unit & 255,
          ],
      ]);
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'name': 'Export.csv', 'bytes': bytes},
      );
      final snapshot = await picker.pick();
      expect(snapshot['status'], 'OK');
      expect(snapshot['kind'], 'text/csv');
      expect(snapshot['text'], original);
      expect(snapshot['sha256'], sha256.convert(bytes).toString());
    });
  }

  test('invalid UTF-16 and embedded binary NULs are not guessed', () async {
    for (final malformed in [
      [0xff, 0xfe, 0x40],
      [0xff, 0xfe, 0x00, 0xd8],
      [0xff, 0xfe, 0x00, 0xd8, 0x41, 0x00],
      [0xfe, 0xff, 0xdc, 0x00],
      [0x41, 0x00, 0x42, 0x00],
      [0xff, 0xfe, 0x00, 0x00, 0x41, 0x00, 0x00, 0x00],
    ]) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'name': 'NotText.txt',
          'bytes': Uint8List.fromList(malformed),
        },
      );
      expect(
        (await picker.pick())['status'],
        'NOT_DOCUMENT',
        reason: '$malformed',
      );
    }
  });
}
