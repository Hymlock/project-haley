import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import '../tool/check_windows_voice_preview_plugins.dart';

void main() {
  const recorder = {
    'name': 'record_windows',
    'native_build': true,
    'dev_dependency': false,
    'dependencies': <String>[],
  };
  List<int> manifest(Object? windows) => utf8.encode(
    jsonEncode({
      'plugins': {
        'android': [
          {'name': 'phone_only'},
        ],
        'windows': windows,
      },
    }),
  );
  test('accepts only the expected recorder inventory on Windows', () {
    expect(isVoicePreviewPluginInventory(manifest([recorder])), isTrue);
    for (final rows in [
      <Object>[],
      [recorder, recorder],
      [
        recorder,
        {'name': 'ffmpeg_kit_flutter_new'},
      ],
      [
        recorder,
        {'name': 'media_kit_libs_windows_video'},
      ],
      [
        {'name': 'speech_to_text_windows'},
      ],
      [
        {
          ...recorder,
          'dependencies': ['another_plugin'],
        },
      ],
    ]) {
      expect(isVoicePreviewPluginInventory(manifest(rows)), isFalse);
    }
  });
  test('malformed or unexpected generated metadata fails closed', () {
    for (final bytes in [
      <int>[],
      [0xff],
      utf8.encode('{'),
      utf8.encode('{"plugins":{}}'),
      manifest(null),
      manifest({'name': 'record_windows'}),
      manifest([
        {...recorder, 'native_build': false},
      ]),
      manifest([
        {...recorder, 'dev_dependency': true},
      ]),
      List<int>.filled(maxPluginManifestBytes + 1, 0x20),
    ]) {
      expect(isVoicePreviewPluginInventory(bytes), isFalse);
    }
  });
}
