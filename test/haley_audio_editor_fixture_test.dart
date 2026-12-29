import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_studio_edits.dart';

void main() {
  final ffmpeg = Platform.environment['HALEY_TEST_FFMPEG'];
  test('exact stereo audio trim consumes [1001, 1999) ms and preserves source', () async {
    final dir = await Directory.systemTemp.createTemp('haley-trim-fixture-');
    addTearDown(() => dir.delete(recursive: true));
    final input = File('${dir.path}/source.wav'), out = File('${dir.path}/edit.wav');
    const frames = 144000, rate = 48000, frameBytes = 4;
    final wav = ByteData(44 + frameBytes * frames);
    void fourCC(int at, String id) {
      for (var i = 0; i < 4; i++) { wav.setUint8(at + i, id.codeUnitAt(i)); }
    }
    void u32(int at, int n) => wav.setUint32(at, n, Endian.little);
    void u16(int at, int n) => wav.setUint16(at, n, Endian.little);
    fourCC(0, 'RIFF'); u32(4, wav.lengthInBytes - 8); fourCC(8, 'WAVE');
    fourCC(12, 'fmt '); u32(16, 16); u16(20, 1); u16(22, 2);
    u32(24, rate); u32(28, rate * frameBytes); u16(32, frameBytes); u16(34, 16);
    fourCC(36, 'data'); u32(40, frameBytes * frames);
    for (final (frame, l, r) in [(48048, 12000, -6000), (95951, -9000, 3000)]) {
      wav.setInt16(44 + frame * 4, l, Endian.little);
      wav.setInt16(46 + frame * 4, r, Endian.little);
    }
    await input.writeAsBytes(wav.buffer.asUint8List());
    final result = await Process.run(ffmpeg!, HaleyStudioEdits.trim(input.path, out.path, 1.001, 1.999));
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final raw = await out.readAsBytes(), clipped = ByteData.sublistView(raw);
    var at = 12;
    while (at + 8 <= raw.length && String.fromCharCodes(raw.sublist(at, at + 4)) != 'data') {
      final chunk = clipped.getUint32(at + 4, Endian.little);
      at += 8 + chunk + (chunk.isOdd ? 1 : 0);
    }
    expect(at + 8, lessThan(raw.length));
    final n = clipped.getUint32(at + 4, Endian.little);
    expect(n ~/ frameBytes, 47904);
    expect(clipped.getInt16(at + 8, Endian.little), 12000);
    expect(clipped.getInt16(at + 10, Endian.little), -6000);
    expect(clipped.getInt16(at + 8 + n - 4, Endian.little), -9000);
    expect(clipped.getInt16(at + 8 + n - 2, Endian.little), 3000);
    expect(await input.readAsBytes(), wav.buffer.asUint8List());
  }, skip: ffmpeg == null ? 'Set HALEY_TEST_FFMPEG to the existing local FFmpeg executable.' : false);
}
