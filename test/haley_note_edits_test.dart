import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_router.dart';
import 'package:private_agent/services/notes_knowledge_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notes = JarvisIntent(type: JarvisIntentType.notes, spoken: '');
  Future<void> seed(List<Map<String, String>> items) async {
    SharedPreferences.setMockInitialValues({'jarvis_notes_knowledge_v1': jsonEncode(items)});
    await HaleyRouter.refreshStores();
  }

  test('a correction changes the one whole match and keeps a shared time unit once', () async {
    await seed([{'id': 'sample', 'title': 'Today', 'content': '2 mugs. Meeting at 2 PM. Report at 12 PM.'}]);
    final result = await HaleyRouter.answer(notes, 'fix the note to say 3 PM instead of 2');
    expect(result, contains('Changed'));
    expect(NotesKnowledgeService.instance.notes.single.content, '2 mugs. Meeting at 3 PM. Report at 12 PM.');
  });

  test('a repeated correction target leaves the note unchanged', () async {
    const content = 'Meeting at 2 PM and alarm at 2 PM.';
    await seed([{'id': 'sample', 'title': 'Today', 'content': content}]);
    expect(await HaleyRouter.answer(notes, 'fix the note to say 3 PM instead of 2 PM'), contains('2 times'));
    expect(NotesKnowledgeService.instance.notes.single.content, content);
  });

  test('a repeated checklist item asks for the specific list before changing anything', () async {
    await seed([
      {'id': 'a', 'title': 'Grocery', 'content': '☐ milk\n☐ milkshake'},
      {'id': 'b', 'title': 'Camping', 'content': '☐ milk'},
    ]);
    final ambiguous = await HaleyRouter.answer(notes, 'check off milk on my checklist');
    expect(ambiguous, contains('Did you mean '));
    expect(NotesKnowledgeService.instance.notes.every((note) => !note.content.contains('☑')), isTrue);
    final exact = await HaleyRouter.answer(notes, 'check off milk on my Grocery checklist');
    expect(exact, contains('Checked off milk on "Grocery"'));
    expect(NotesKnowledgeService.instance.notes.firstWhere((note) => note.id == 'a').content, '☑ milk\n☐ milkshake');
    expect(NotesKnowledgeService.instance.notes.firstWhere((note) => note.id == 'b').content, '☐ milk');
  });

  test('voice undo removes only the note the direct route just saved, not the newest edited note', () async {
    await seed([{'id': 'other', 'title': 'Unrelated', 'content': 'Never remove this', 'updatedAt': '2090-01-01'}]);
    HaleyRouter.endNoteUndo();
    expect(await HaleyRouter.answer(notes, 'delete the last note'), contains('Nothing changed'));
    expect(await HaleyRouter.answer(notes, 'take a note that I need new batteries'), contains('Note saved'));
    expect(NotesKnowledgeService.instance.notes, hasLength(2));
    expect(await HaleyRouter.answer(notes, "don't save that note"), 'I took back the note I just added.');
    expect(NotesKnowledgeService.instance.notes.single.id, 'other');
    expect(await HaleyRouter.answer(notes, "don't save that note"), contains('Nothing changed'));
  });

  test('a changed note or a queued/reworded undo is refused', () async {
    await seed([]);
    HaleyRouter.endNoteUndo();
    await HaleyRouter.answer(notes, 'take a note that the part is blue');
    final saved = NotesKnowledgeService.instance.notes.single;
    await NotesKnowledgeService.instance.updateNote(saved.id, content: 'Newer owner edit');
    expect(await HaleyRouter.answer(notes, "don't save that note"), contains('could not confirm'));
    expect(NotesKnowledgeService.instance.notes.single.content, 'Newer owner edit');
    await HaleyRouter.answer(notes, 'take a note that the part is red');
    expect(await HaleyRouter.answer(notes, "don't save that note", allowNoteUndo: false), contains('Nothing changed'));
    expect(NotesKnowledgeService.instance.notes, hasLength(2));
  });
}
