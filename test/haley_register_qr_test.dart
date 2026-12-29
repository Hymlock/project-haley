import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_pictures.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test('${card ? 'wake card' : 'screen'} asks for literal QR data', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final speak = card ? h.card : h.screen;
      final calls = <Object?>[];
      final picture = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1]);
      haleyPictureBoard.closeAll();
      addTearDown(haleyPictureBoard.closeAll);
      h.answers['haley/picture.qrMake'] = (args) {
        calls.add(args);
        return {'status': 'OK', 'bytes': picture};
      };
      await speak('make a QR code for my wifi name');
      expect(h.spoken, contains('What exact text or link'));
      expect(calls, isEmpty);
      expect(haleyPictureBoard.cards.value, isEmpty);
      await speak('make a QR code containing SampleWiFi');
      expect(calls, [containsPair('text', 'SampleWiFi')]);
      expect(h.spoken, contains('Here is the QR code'));
      expect(haleyPictureBoard.front?.bytes, picture);
    });
  }
}
