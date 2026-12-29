// Dec 29, 64-bit final: a new document made in the panel, not saved, could not be let go: her
// advice said to tap Discard on a document screen that shows the app's document, not the panel's.
// "discard Shed List" (and "discard the document", "close it") now asks first, where it is.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final ws = HaleyDocumentWorkspace.instance;

  Future<HaleyBothWays> withShedList() async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    h.answers['haley/document.reset'] = (_) => null;
    h.answers['haley/document.openFromFolder'] = (_) => {'status': 'OK', 'captureId': 'c1', 'sha256': 'a' * 64,
        'kind': 'text/plain', 'name': 'Notes.txt', 'text': 'Buy seeds'};
    h.answers['haley/files.currentTree'] = (_) => {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1};
    await ws.close(discard: true);
    expect(await ws.newDocument('Shed List', 'Rake, hose, twine.'), isA<DocDone>());
    expect(ws.unsavedWork, isTrue);
    addTearDown(() => ws.close(discard: true));
    return h;
  }

  test('her advice names words that work where the document is, new and edited alike', () async {
    await withShedList();
    final out = await ws.open(fromFolder: 'Notes.txt');
    expect(out.spoken, contains('"discard Shed List" to throw it away'));
    expect(out.spoken, isNot(contains('document screen')));
  });

  test('the panel: "discard Shed List" asks first; no keeps it; yes discards; then the other document opens', () async {
    final h = await withShedList();
    // The exact words from her advice, through the panel's own turn.
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    expect(h.spoken, 'Discard "Shed List"? The text that isn\'t saved will be lost. Say yes to discard it, or no to keep it.');
    expect(ws.source?.name, 'Shed List', reason: 'nothing is thrown away before a yes');
    await h.card('no', dispatchFromHome: true, fresh: false);
    expect(h.spoken, contains('I kept "Shed List"'));
    expect(ws.text, 'Rake, hose, twine.');
    for (final words in ['discard the document', 'close it', 'Discard Shed List.']) {
      await h.card(words, dispatchFromHome: true, fresh: false);
      expect(h.spoken, startsWith('Discard "Shed List"?'), reason: words);
      await h.card('play some music', dispatchFromHome: true, fresh: false);
      expect(ws.source?.name, 'Shed List', reason: '$words: without a clear yes she keeps it');
    }
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    await h.card('yes', dispatchFromHome: true, fresh: false);
    expect(h.spoken, 'Discarded "Shed List". Nothing was saved.');
    expect(ws.source, isNull);
    final opened = await ws.open(fromFolder: 'Notes.txt');
    expect(opened, isA<DocDone>(), reason: 'the other document opens now: ${opened.spoken} ${h.trace}');
    expect(ws.source?.name, 'Notes.txt');
  });

  test('a late yes never discards newer work: changed text, a same-name replacement, a lock in between', () async {
    final h = await withShedList();
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    ws.editText('Rake, hose, twine, gloves.', owner: true);
    await h.card('yes', dispatchFromHome: true, fresh: false);
    expect(h.spoken, startsWith('Nothing was discarded'));
    expect(ws.text, 'Rake, hose, twine, gloves.');
    // Replaced by another document of the same name before the yes.
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    await ws.close(discard: true);
    expect(await ws.newDocument('Shed List', 'A different list.'), isA<DocDone>());
    await h.card('yes', dispatchFromHome: true, fresh: false);
    expect(h.spoken, startsWith('Nothing was discarded'));
    expect(ws.text, 'A different list.');
    // Locked between the question and the yes: the question ends; a yes after unlocking does nothing.
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    await h.card('yes', dispatchFromHome: true, fresh: false, unlocked: false);
    expect(ws.text, 'A different list.');
    await h.card('yes', dispatchFromHome: true, fresh: false);
    expect(ws.text, 'A different list.', reason: 'the lock ended the question: ${h.spoken}');
    expect(ws.source?.name, 'Shed List');
  });

  test('any edit between the question and the yes (a table cell too, which leaves the text as it is) discards nothing', () async {
    final h = await withShedList();
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    // Same text, one more edit: what a cell edit does (editCell -> _afterEdit -> _edited()).
    ws.editText('Rake, hose, twine.', owner: true);
    await h.card('yes', dispatchFromHome: true, fresh: false);
    expect(h.spoken, startsWith('Nothing was discarded'));
    expect(ws.source?.name, 'Shed List');
  });

  test('"discard it" while the question waits is its yes, not a new question', () async {
    final h = await withShedList();
    await h.card('discard Shed List', dispatchFromHome: true, fresh: false);
    await h.card('discard it', dispatchFromHome: true, fresh: false);
    expect(h.spoken, 'Discarded "Shed List". Nothing was saved.');
    expect(ws.source, isNull);
  });

  test("in Haley's app too: typed \"discard Shed List\" asks first, then yes discards", () async {
    final h = await withShedList();
    await h.screen('discard Shed List', fresh: false);
    expect(h.spoken, startsWith('Discard "Shed List"?'), reason: h.trace.join(' '));
    expect(ws.source?.name, 'Shed List');
    await h.screen('yes', fresh: false);
    expect(h.spoken, 'Discarded "Shed List". Nothing was saved.');
    expect(ws.source, isNull);
  });

  test('another name, or nothing unsaved, is not this; locked, nothing is discarded', () async {
    final h = await withShedList();
    await h.card('discard Garden Notes', dispatchFromHome: true, fresh: false);
    expect(h.spoken, isNot(contains('Discard "Shed List"')));
    expect(ws.source?.name, 'Shed List');
  });
}
