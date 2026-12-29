import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/notes_knowledge_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('both surfaces count notes without exposing contents or asking a model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    SharedPreferences.setMockInitialValues({
      'jarvis_notes_knowledge_v1':
          '[{"id":"n","title":"Boiler code","content":"fixture only, not to be spoken"}]',
    });
    await NotesKnowledgeService.instance.refresh();
    const words = 'search my notes for the boiler code';
    await h.card(words, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    await h.card(words);
    final card = h.spoken;
    expect(card, 'I found one matching note. Open Notes to view it.');
    await h.screen(words);
    expect(h.spoken, card);
    expect(h.asked, isEmpty);
  });
}
