// Dec 29: with more than 20 items in the approved folder, a saved file past the 20th was
// "not found". Opening by name looks at the whole folder, and "did not find" comes only after a
// complete look; a listing that stopped early says there is more.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_folder_ops.dart';

const _doc = MethodChannel('test/document-large');
const _folder = MethodChannel('test/folder-large');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late Object? folderList;

  List<Map<String, Object?>> crowd(String wantedLast) => [
        for (var i = 1; i <= 6; i++) {'name': 'Folder $i', 'directory': true},
        for (var i = 1; i <= 20; i++) {'name': 'Note $i copy.docx', 'directory': false, 'openKey': i.toRadixString(16).padLeft(64, '0')},
        {'name': wantedLast, 'directory': false, 'openKey': 'f' * 64},
      ];

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(_folder, (call) async {
      calls.add(call);
      return switch (call.method) {
        'listSelectedFolder' => folderList,
        'currentTree' => {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1},
        _ => {'status': 'OK'},
      };
    });
    messenger.setMockMethodCallHandler(_doc, (call) async {
      calls.add(call);
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
  });

  HaleyDocumentWorkspace make() => HaleyDocumentWorkspace(document: _doc, folder: _folder);

  bool deniedIt(DocOutcome out) => out is DocFailed && out.spoken.contains('did not find');

  for (final wanted in ['Garden plan.docx', 'Fruit stock.xlsx', 'Picnic.pptx', 'Shopping list.txt']) {
    test('$wanted as the 27th item of a folder with subfolders is found, not denied', () async {
      folderList = {'items': crowd(wanted)};
      final ws = make();
      expect((await ws.documentFolderListing()).names, contains(wanted));
      final out = await ws.openByName(wanted.substring(0, wanted.lastIndexOf('.')),
          spreadsheetOnly: wanted.endsWith('.xlsx'));
      expect(deniedIt(out), isFalse, reason: out.spoken);
      expect(out, isNot(isA<DocChoose>()));
      // Matched and handed to the opener (this test build has no Office engine, so that says so).
      expect(out.spoken, isNot(contains('find')));
    });
  }

  test('two similar names past the 20th are offered as a choice, never one guessed or denied', () async {
    folderList = {
      'items': [
        ...crowd('Budget 2026.xlsx'),
        {'name': 'Budget 2026 copy.xlsx', 'directory': false, 'openKey': 'e' * 64},
      ],
    };
    final out = await make().openByName('budget 2026 copy');
    expect(deniedIt(out), isFalse, reason: out.spoken);
    final again = await make().openByName('budget');
    expect(again, isA<DocChoose>());
    expect((again as DocChoose).options, containsAll(['Budget 2026.xlsx', 'Budget 2026 copy.xlsx']));
  });

  test('a listing that stopped early never says the file is not there', () async {
    folderList = {'items': crowd('Other.docx'), 'more': true};
    final out = await make().openByName('Holiday letter');
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('more than I can list'));
    expect(out.spoken, isNot(contains('in your Haley folder.')));
  });

  test('a complete listing may say it is not there', () async {
    folderList = {'items': crowd('Other.docx')};
    final out = await make().openByName('Holiday letter');
    expect(out.spoken, 'I did not find "Holiday letter" in your Haley folder.');
  });

  test('folder search past a cut-off listing says there is more, a complete one says not found', () {
    final entries = [for (var i = 1; i <= 30; i++) FolderEntry('Notes/Note $i.txt')];
    expect(HaleyFolderOps.find(FolderListing(entries, 30), 'Holiday letter').ask,
        'I could not find a file called "Holiday letter" in your Haley folder.');
    expect(HaleyFolderOps.find(FolderListing(entries, 900, more: true), 'Holiday letter').ask,
        contains('in the part of your Haley folder I could check'));
    expect(HaleyFolderOps.find(FolderListing(entries, 30), 'Note 30').hit?.path, 'Notes/Note 30.txt');
  });
}
