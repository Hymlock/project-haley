import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  for (final wake in [false, true]) {
    test('${wake ? 'wake' : 'app'} distinguishes a phrase from an unselected page',
        () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final requested = <Map<Object?, Object?>>[];
      h.answers['haley/models.line'] = (_) => ['m2m100'];
      h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
      h.answers['haley/translate.translate'] = (args) {
        requested.add((args as Map).cast<Object?, Object?>());
        return {'ok': true, 'result': 'Buenos dias'};
      };
      Future<void> use(String words) async {
        if (wake) {
          await h.card(words);
        } else {
          await h.screen(words);
        }
      }

      await use('translate good morning to Spanish');
      expect(h.spoken, 'Buenos dias', reason: h.trace.toString());
      expect(requested, hasLength(1));
      expect(requested.single, containsPair('text', 'good morning'));
      expect(requested.single, containsPair('to', 'es'));

      await use('translate this page to Spanish');
      expect(h.spoken, contains('Open a document first'), reason: h.trace.toString());
      expect(requested, hasLength(1));
      expect(h.trace.where((c) => c.startsWith('haley/live_camera.open')), isEmpty);
    });
  }
}
