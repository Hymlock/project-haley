import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const reservationWords = [
    'book a table for two tonight',
    'please reserve a table at the Italian restaurant',
    'could you book a table for six?',
  ];

  test('reservation wording does not belong to the document planner', () {
    final documents = HaleyDocumentTools.instance;
    for (final said in reservationWords) {
      expect(documents.routesGoal(said), isFalse, reason: said);
      expect(documents.wants(said), isFalse, reason: said);
    }
    for (final said in ['sort a table by name', 'draft a note about booking a table']) {
      expect(documents.routesGoal(said), isTrue, reason: said);
    }
  });

  test('the same reservation request never opens a document task on app and wake', () async {
    final haley = await HaleyBothWays.start(binding, standIn: false);
    const said = 'book a table for two tonight';
    await haley.card(said);
    final cardSpeech = haley.spoken;
    final cardTrace = haley.trace;
    expect(haley.result['launch'], isNull);
    await haley.screen(said);
    for (final speech in [cardSpeech, haley.spoken]) {
      expect(speech, isNot(contains('No document open')));
      expect(speech, isNot(contains('finish that with the document')));
      expect(speech.toLowerCase(), isNot(contains('reservation confirmed')));
    }
    for (final calls in [cardTrace, haley.trace]) {
      expect(calls.where((call) => call.startsWith('haley/document') || call.endsWith('.open') || call.endsWith('.send')), isEmpty);
    }
    // The wake card may also read local status; neither route may perform an action.
  });
}
