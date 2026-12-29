import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_office_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test(
      '${card ? 'wake card' : 'screen'} targets B7 in the open workbook',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final go = card ? h.card : h.screen;
        final calls = <Map>[];
        await go('set cell B7 to 125', before: () => seedOfficeCell(h, calls));
        verifyOfficeCell(h, calls);
        await HaleyDocumentWorkspace.instance.close();
      },
    );
  }
}
