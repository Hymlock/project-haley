import 'package:flutter_test/flutter_test.dart';
import 'package:haley_pc/windows_text_preview_launcher.dart';

void main() {
  test('ordinary app launch cannot enable the dev preview', () {
    expect(configureWindowsTextPreview([]), isNull);
    expect(configureWindowsTextPreview(['--local-text-preview']), isNull);
    expect(
      configureWindowsTextPreview(['--random', r'D:\Models\test.gguf']),
      isNull,
    );
    expect(
      configureWindowsTextPreview([
        '--local-text-preview',
        r'D:\Models\test.gguf',
      ]),
      isNull,
    );
  });

  test('preview model path must be fully qualified and unambiguous', () {
    expect(isWindowsPreviewModelPath(r'D:\Models\Sample model.gguf'), isTrue);
    expect(isWindowsPreviewModelPath(r'D:\Concert\LPT10.gguf'), isTrue);
    for (final path in [
      r'D:\Models\NUL.gguf',
      'D:\\Models\\Com\u00B9.gguf',
      r'D:\LPT2\Sample.gguf',
      r'D:\Models\prn.record.gguf',
      r'\\server\share\model.gguf',
      r'\\?\D:\model.gguf',
      r'D:model.gguf',
      r'D:\models\..\model.gguf',
      r'D:\models\model.gguf:track.gguf',
      r'D:\models\config.exe',
      r'D:\models.\model.gguf',
      'D:\\models\\model.gguf\n',
    ]) {
      expect(isWindowsPreviewModelPath(path), isFalse, reason: path);
    }
  });
}
