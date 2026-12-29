import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'support/haley_both_ways.dart';
import 'support/haley_register_document_fixtures.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test(
      '${card ? 'wake card' : 'screen'} stages a named spreadsheet but waits before writing',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final planned = <String>[];
        final writes = <Object?>[];
        void seed() => seedNewSheet(h, planned, writes);
        const said = 'make a new spreadsheet called groceries';
        if (card) {
          await h.card(said, before: seed);
        } else {
          await h.screen(said, before: seed);
        }
        expect(planned, ['sheet_create']);
        expect(h.spoken, contains('groceries.xlsx'));
        expect(h.spoken, contains('Say yes'));
        expect(HaleyDocumentTools.instance.hasPendingReply, isTrue);
        expect(writes, isEmpty);
        HaleyDocumentTools.endSession();
      },
    );
  }
}
