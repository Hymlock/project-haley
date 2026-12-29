import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_knowledge_screen.dart';
import 'package:private_agent/services/haley_knowledge.dart';

class _Knowledge extends HaleyKnowledge {
  int searches = 0;
  Completer<bool> receipt = Completer<bool>();

  @override
  Future<void> refreshIfStale() async {}

  @override
  Future<KnowledgeStatus> status() async =>
      const KnowledgeStatus({'note': 1}, 'test', null);

  @override
  Future<List<KnowledgeHit>> search(String query, {int limit = 8}) async {
    searches++;
    return const [KnowledgeHit('Synthetic note', 'Test', 'note', '', null)];
  }

  @override
  Future<bool> clear() => receipt.future;
}

void main() {
  testWidgets(
    'failed clear retains hits and blocks keyboard search until done',
    (tester) async {
      final knowledge = _Knowledge();
      await tester.pumpWidget(
        MaterialApp(home: HaleyKnowledgeScreen(knowledge: knowledge)),
      );
      final field = find.byType(TextField);
      await tester.enterText(field, 'sample');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Synthetic note'), findsOneWidget);
      expect(knowledge.searches, 1);

      Future<void> confirmClear() async {
        await tester.tap(find.byTooltip('Empty the index'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Empty'));
        await tester.pump(const Duration(milliseconds: 350));
      }

      await confirmClear();
      await tester.showKeyboard(field);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(knowledge.searches, 1);
      knowledge.receipt.complete(false);
      await tester.pumpAndSettle();
      expect(find.text('Haley could not empty the index.'), findsOneWidget);
      expect(find.text('The index is empty.'), findsNothing);
      expect(find.text('Synthetic note'), findsOneWidget);

      knowledge.receipt = Completer<bool>();
      await confirmClear();
      knowledge.receipt.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('The index is empty.'), findsOneWidget);
      expect(find.text('Synthetic note'), findsNothing);
    },
  );
}
