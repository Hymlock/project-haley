import 'dart:convert';
import 'dart:typed_data' show Endian;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

/// Windows transport for the shared document workspace's explicit [pick] entry.
/// Only the owner-chosen file's name and bounded snapshot reach Dart.
class WindowsTextDocumentPicker {
  factory WindowsTextDocumentPicker({
    MethodChannel channel = const MethodChannel(
      'com.projecthaley/windows_model_setup',
    ),
  }) => WindowsTextDocumentPicker._(channel);

  WindowsTextDocumentPicker._(this._channel);

  static const maxBytes = 256 * 1024;
  final MethodChannel _channel;
  var _capture = 0;

  Future<Map<String, Object?>> pick() async {
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'pickTextDocument',
      );
      if (result == null) return {'status': 'CANCELLED'};
      final name = result['name'];
      final bytes = result['bytes'];
      if (name is! String ||
          name.isEmpty ||
          name.contains(RegExp(r'[/\\]')) ||
          bytes is! Uint8List ||
          !RegExp(r'\.(txt|csv)$', caseSensitive: false).hasMatch(name)) {
        return {'status': 'NOT_DOCUMENT'};
      }
      if (bytes.length > maxBytes) return _tooLarge();
      final text = _decodeText(bytes);
      return {
        'status': 'OK',
        'name': name,
        'captureId': 'windows-text-${++_capture}',
        'sha256': sha256.convert(bytes).toString(),
        'text': text,
        'kind': name.toLowerCase().endsWith('.csv') ? 'text/csv' : 'text/plain',
        'page': 0,
        'pages': 1,
      };
    } on FormatException {
      return {
        'status': 'NOT_DOCUMENT',
        'spoken':
            'Use UTF-8 text, or UTF-16 text saved with a byte-order mark.',
      };
    } on PlatformException catch (error) {
      return switch (error.code) {
        'document_too_large' => _tooLarge(),
        'document_unsupported' => {'status': 'NOT_DOCUMENT'},
        'document_unavailable' => {
          'status': 'NOT_DOCUMENT',
          'spoken': 'I could not read the selected file. Open it again.',
        },
        _ => {'status': 'UNAVAILABLE'},
      };
    } on MissingPluginException {
      return {'status': 'UNAVAILABLE'};
    }
  }

  // Windows programs can export TXT and CSV in either UTF-16 byte order.
  // Do not guess encodings: unmarked files are strictly UTF-8.
  static String _decodeText(Uint8List bytes) {
    final littleEndian =
        bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe;
    final bigEndian = bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff;
    final String text;
    if (littleEndian || bigEndian) {
      if (bytes.length.isOdd) throw const FormatException('Odd UTF-16 size');
      final data = ByteData.sublistView(bytes);
      final order = littleEndian ? Endian.little : Endian.big;
      final codePoints = <int>[];
      for (var i = 2; i < bytes.length; i += 2) {
        final first = data.getUint16(i, order);
        if (first >= 0xd800 && first <= 0xdbff) {
          i += 2;
          if (i == bytes.length) {
            throw const FormatException('Incomplete UTF-16 pair');
          }
          final second = data.getUint16(i, order);
          if (second < 0xdc00 || second > 0xdfff) {
            throw const FormatException('Invalid UTF-16 pair');
          }
          codePoints.add(0x10000 + ((first - 0xd800) << 10) + second - 0xdc00);
        } else {
          if (first >= 0xdc00 && first <= 0xdfff) {
            throw const FormatException('Unexpected UTF-16 low surrogate');
          }
          codePoints.add(first);
        }
      }
      text = String.fromCharCodes(codePoints);
    } else {
      text = utf8.decode(bytes);
    }
    if (text.contains('\u0000')) throw const FormatException('NUL in text');
    return text;
  }

  static Map<String, Object?> _tooLarge() => {
    'status': 'LIMIT',
    'spoken': 'That file is too large for this text preview.',
  };
}
