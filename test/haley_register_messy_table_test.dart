import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_messy_table_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'messy table changes docking once on the screen and active wake board',
    () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final fixture = RegisterMessyTable();
      await h.screen(sampleMessyTable, before: fixture.seed);
      fixture.verify(h, wake: false);
      await h.card(
        sampleMessyTable,
        before: fixture.seed,
        panelCards: picturePanelFixture,
      );
      fixture.verify(h, wake: true);
    },
  );
}
