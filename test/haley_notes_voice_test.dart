import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/notes_knowledge_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('voice query is explicit, bounded, and notes only', () {
    final subject = NotesKnowledgeService.voiceSearchSubject;
    expect(subject('Please SEARCH my notes for tyre pressure?'), 'tyre pressure');
    expect(subject('search notes for red OR blue'), 'red OR blue');
    expect(subject('search my documents for tyre pressure'), isNull);
    expect(subject('say search my notes for tyre pressure'), isNull);
    expect(subject('search my notes for '), isNull);
    expect(subject('search my notes for ${List.filled(161, "x").join()}'), isNull);
  });

  test('fresh concurrent recall loads stored notes and speaks counts only', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({
      'jarvis_notes_knowledge_v1':
          '[{"id":"a","title":"Tyre pressure","content":"private details"}]',
    });
    final notes = NotesKnowledgeService.instance;
    final results = await Future.wait([
      notes.countMatchesSpoken('tyre'),
      notes.countMatchesSpoken('pressure'),
    ]);
    expect(results, List.filled(2, 'I found one matching note. Open Notes to view it.'));
    expect(await notes.countMatchesSpoken('archive'), 'I found no matching notes.');
    expect(await notes.countMatchesSpoken('  '), 'Tell me what to search for in your notes.');
  });
}
