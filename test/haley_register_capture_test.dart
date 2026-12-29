import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_captures.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_capture_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test('${card ? 'wake card' : 'screen'} describes the picture actually given', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      addTearDown(HaleyCaptures.instance.drop);
      final go = card ? h.card : h.screen;
      final seen = <Uint8List>[];
      await go(capturedPhotoQuestion, before: () => seedCapturedPhoto(h, seen));
      expect(seen, hasLength(1), reason: '${h.spoken} ${h.trace}');
      expect('${h.spoken} ${h.spokenLocally}', contains(capturedPhotoAnswer));
      if (card) expect(h.result['privateRead'], isTrue);
    });
  }
}
