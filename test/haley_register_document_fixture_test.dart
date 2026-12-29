import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'support/haley_both_ways.dart';

import 'support/haley_register_document_fixtures.dart';

void main() {
  // A new or edited document left unsaved by one test is not the next test's (Dec 29 guard).
  setUp(() async {
    if (HaleyDocumentWorkspace.instance.unsavedWork) await HaleyDocumentWorkspace.instance.close(discard: true);
  });
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final card in [false, true]) {
    test(
      '${card ? 'wake card' : 'screen'} prepares a real document draft before asking to save it',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final steps = <String>[], writes = <Object?>[];
        void seed() => seedPlantDraft(h, steps: steps, writes: writes);
        if (card) {
          await h.card(shortPlant, before: seed);
        } else {
          await h.screen(shortPlant, before: seed);
        }
        expect(steps, contains('doc_write'));
        expect(h.spoken, contains('Houseplant Care.docx'));
        expect(h.spoken, contains('Shall I save'));
        expect(
          HaleyDocumentWorkspace.instance.text,
          contains('Water only when'),
        );
        expect(
          writes,
          isEmpty,
          reason: 'The owner has not agreed to save yet.',
        );
      },
    );
    test(
      '${card ? 'wake card' : 'screen'} edits the open draft only',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final steps = <String>[];
        Future<void> seed() => seedTextEdit(h, steps);
        const said = 'replace Monday with Tuesday in this document';
        if (card) {
          await h.card(said, before: seed);
        } else {
          await h.screen(said, before: seed);
        }
        expect(steps, contains('doc_edit_text'));
        expect(
          HaleyDocumentWorkspace.instance.text,
          'The appointment is Tuesday.',
        );
        expect(h.trace.where((e) => e == 'haley/files.createFile'), isEmpty);
      },
    );
    test(
      '${card ? 'wake card' : 'screen'} opens the chosen spreadsheet without touching the other file',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final opened = <Object?>[];
        void seed() => seedBudgetOpen(h, opened);
        const said = 'open the budget spreadsheet';
        if (card) {
          await h.card(said, before: seed);
        } else {
          await h.screen(said, before: seed);
        }
        expect(opened, hasLength(1));
        expect(opened.single, containsPair('name', 'Budget.csv'));
        expect(HaleyDocumentWorkspace.instance.source?.name, 'Budget.csv');
      },
    );
  }
}
