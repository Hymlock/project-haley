// Dec 29: opening another file threw a new, unsaved document away. Every route that replaces or
// closes the current document keeps unsaved work and says so, as for unsaved Office edits.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/routine_dispatch.dart' show ConfirmationSource;

const _doc = MethodChannel('test/unsaved-doc');
const _folder = MethodChannel('test/unsaved-folder');
const _office = MethodChannel('test/unsaved-office');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final opens = <String>[];

  setUp(() {
    opens.clear();
    messenger.setMockMethodCallHandler(_doc, (call) async {
      if (call.method == 'reset') return null;
      opens.add(call.method);
      return {'status': 'OK', 'captureId': 'c1', 'sha256': 'a' * 64, 'kind': 'text/plain', 'name': 'Notes.txt', 'text': 'Buy seeds'};
    });
    messenger.setMockMethodCallHandler(_folder, (call) async => switch (call.method) {
          'currentTree' => {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1},
          'createFile' => {'status': 'OK', 'name': 'Garden.txt', 'uri': 'content://synthetic/doc/Garden.txt'},
          _ => {'status': 'OK', 'items': []},
        });
    messenger.setMockMethodCallHandler(_office, (call) async {
      opens.add('office ${call.method}');
      return {'status': 'OK', 'sessionId': 9, 'name': 'Fruit stock.xlsx', 'modified': false};
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
    messenger.setMockMethodCallHandler(_office, null);
  });

  HaleyDocumentWorkspace make() => HaleyDocumentWorkspace(document: _doc, folder: _folder, office: _office);

  Future<HaleyDocumentWorkspace> withDraft() async {
    final ws = make();
    expect(await ws.newDocument('Garden', 'Water the beans at dusk.'), isA<DocDone>());
    expect(ws.unsavedWork, isTrue);
    return ws;
  }

  void kept(HaleyDocumentWorkspace ws, DocOutcome out) {
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains("not saved yet, so I kept it"));
    expect(ws.source?.name, 'Garden');
    expect(ws.text, 'Water the beans at dusk.');
    expect(opens, isEmpty, reason: 'nothing else was opened over it');
  }

  test('open by name, touch, camera, picker and share keep a new unsaved document', () async {
    final ws = await withDraft();
    kept(ws, await ws.open(fromFolder: 'Notes.txt'));
    kept(ws, await ws.open(fromFolder: 'Notes.txt', approvedSelectionKey: 'b' * 64));
    kept(ws, await ws.open(camera: true));
    kept(ws, await ws.open(pick: true));
    kept(ws, await ws.open(shared: 'share-1'));
  });

  test('a second new document and a plain close keep it too; discard and save let it go', () async {
    final ws = await withDraft();
    kept(ws, await ws.newDocument('Other', 'Something else.'));
    await ws.close();
    expect(ws.source?.name, 'Garden');
    expect(ws.status, contains('not saved yet'));
    await ws.close(discard: true);
    expect(ws.source, isNull);
    expect(ws.unsavedWork, isFalse);
  });

  test('an empty new document, or one with nothing written yet, is not held', () async {
    final ws = make();
    await ws.newDocument('Blank', '', blank: true);
    expect(ws.unsavedWork, isFalse);
    expect(await ws.open(fromFolder: 'Notes.txt'), isNot(isA<DocFailed>()));
  });

  test('an opened text document edited and not saved is kept; unedited it is replaced freely', () async {
    final ws = make();
    await ws.open(fromFolder: 'Notes.txt');
    expect(ws.unsavedWork, isFalse);
    opens.clear();
    expect(await ws.open(fromFolder: 'Notes.txt'), isNot(isA<DocFailed>()));
    ws.editText('Buy seeds and twine');
    expect(ws.unsavedWork, isTrue);
    opens.clear();
    final out = await ws.open(fromFolder: 'Other.txt');
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('has edits that are not saved'));
    expect(ws.text, 'Buy seeds and twine');
    expect(opens, isEmpty);
  });

  test('a document the other engine opened (watcher, card full screen) never replaces the draft', () async {
    final ws = await withDraft();
    expect(await ws.adoptOffice(), isFalse);
    expect(await ws.adoptOffice(9), isFalse);
    expect(ws.source?.name, 'Garden');
    expect(ws.text, 'Water the beans at dusk.');
    expect(ws.status, contains('Fruit stock.xlsx stays open on its card'));
  });

  test('a camera capture handed over does not replace the draft', () async {
    final ws = await withDraft();
    ws.adopt({'status': 'OK', 'captureId': 'c2', 'sha256': 'b' * 64, 'kind': 'camera'});
    expect(ws.source?.name, 'Garden');
    expect(ws.text, 'Water the beans at dusk.');
  });

  test('an edited page is not turned or read again over the edits', () async {
    final ws = make();
    await ws.open(fromFolder: 'Notes.txt');
    ws.editText('Buy seeds and twine');
    opens.clear();
    expect(await ws.open(page: 0), isA<DocFailed>());
    expect(await ws.read(), isA<DocFailed>());
    expect(ws.text, 'Buy seeds and twine');
    expect(opens, isEmpty);
  });

  test('a new draft edited by hand and then saved is let go: another file opens', () async {
    final ws = await withDraft();
    ws.editText('Water the beans at dusk. And the peas.');
    final review = await ws.prepareNewSave('txt');
    expect(review, isA<DocConfirm>(), reason: review.spoken);
    final saved = await ws.confirm((review as DocConfirm).token, ConfirmationSource.onScreenTap);
    expect(saved, isA<DocDone>(), reason: saved.spoken);
    expect(ws.unsavedWork, isFalse);
    expect(await ws.open(fromFolder: 'Notes.txt'), isNot(isA<DocFailed>()));
  });

  test('a cancelled or failed save keeps it held', () async {
    final ws = await withDraft();
    messenger.setMockMethodCallHandler(_folder, (call) async => switch (call.method) {
          'currentTree' => {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1},
          _ => {'status': 'LOCKED'},
        });
    final review = await ws.prepareNewSave('txt') as DocConfirm;
    expect(await ws.confirm(review.token, ConfirmationSource.onScreenTap), isA<DocFailed>());
    expect(ws.unsavedWork, isTrue);
  });
}
