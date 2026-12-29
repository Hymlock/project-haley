import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_code_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    final side = card ? 'wake' : 'screen';
    for (final undo in [false, true]) {
      test(
        '$side ${undo ? 'undoes' : 'reviews'} an exact CSS change',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          final root = await Directory.systemTemp.createTemp(
            'haley-register-code',
          );
          final fixture = RegisterCodeFixture(root, undo: undo);
          addTearDown(() async {
            fixture.voice.view.dispose();
            await root.delete(recursive: true);
          });
          final go = card ? h.card : h.screen;
          await go(
            undo ? 'undo that change' : 'make the heading blue',
            before: () => fixture.seed(h, side),
          );
          await fixture.verify(h, side);
        },
      );
    }
  }
}
