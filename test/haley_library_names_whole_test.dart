import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// A picture's name in her library is her whole request: it was cut at 80 letters, mid-word, and
// full screen showed "...at sunset with mountain" (RedMagic, Dec 31). File names keep their limit.
void main() {
  final writer = File('android/app/src/main/java/com/local/haley/agent/export/SafExportWriter.java').readAsStringSync();
  final catalog = File('android/app/src/main/java/com/local/haley/agent/export/GeneratedImageCatalog.java').readAsStringSync();

  test('the library keeps names whole up to 240 letters, and cuts only at a word', () {
    expect(writer, contains('public static String cleanLabel(String in)'));
    expect(writer, contains('return cut(s, 240);'));
    expect(writer, contains("int space = s.lastIndexOf(' ', max);"));
    expect(catalog, isNot(contains('cleanName(label)')));
    expect(RegExp(r'cleanLabel\(label\)').allMatches(catalog).length, 3);
  });

  test('file names still stop at 80, and at a word', () {
    expect(writer, contains('return cut(s, 80);'));
  });
  test('saving or using a whole name as a ringtone is not refused at 120 letters', () {
    final images = File('android/app/src/main/java/com/local/haley/agent/HaleyGeneratedImages.java').readAsStringSync();
    final audio = File('android/app/src/main/java/com/local/haley/agent/HaleyGeneratedAudio.java').readAsStringSync();
    expect(images, isNot(contains('label.length() > 120')));
    expect(audio, isNot(contains('label.length() > 120')));
  });
}
