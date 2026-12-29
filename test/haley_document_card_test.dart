// The Home document card's way into Haley (JarvisService.openResult, kind "document"):
// HaleyDocumentResult opens that exact file from its news id, never a similarly named one,
// and gives its details. Real workspace and folder classes; only the native bridges are
// stood in for.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_result.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_folder_ops.dart';

const _doc = MethodChannel('test/card-document');
const _folder = MethodChannel('test/card-folder');
const _office = MethodChannel('test/card-office');

const _uri = 'content://com.android.externalstorage.documents/tree/primary%3AHaley'
    '/document/primary%3AHaley%2FHouseplant%20Care.docx';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> opened;
  late List<Map<String, Object?>> files;

  setUp(() {
    opened = [];
    files = [
      {'path': 'Houseplant Care.docx', 'name': 'Houseplant Care.docx', 'directory': false, 'size': 2150},
      {'path': 'Houseplant Care 2.docx', 'name': 'Houseplant Care 2.docx', 'directory': false, 'size': 10},
      {'path': 'Notes', 'name': 'Notes', 'directory': true, 'size': 0},
      {'path': 'Notes/Houseplant Care.docx', 'name': 'Houseplant Care.docx', 'directory': false, 'size': 99},
      {'path': 'Plan.txt', 'name': 'Plan.txt', 'directory': false, 'size': 512},
    ];
    messenger.setMockMethodCallHandler(_folder, (call) async =>
        call.method == 'listTree' ? {'items': files, 'total': files.length, 'more': false} : null);
    messenger.setMockMethodCallHandler(_office, (call) async {
      opened.add(call);
      return call.method == 'open' ? {'status': 'OK'} : null;
    });
    messenger.setMockMethodCallHandler(_doc, (call) async {
      opened.add(call);
      return null;
    });
  });
  tearDown(() {
    for (final c in [_doc, _folder, _office]) {
      messenger.setMockMethodCallHandler(c, null);
    }
  });

  HaleyDocumentResult result() => HaleyDocumentResult(
        workspace: HaleyDocumentWorkspace(document: _doc, folder: _folder, office: _office),
        folder: HaleyFolderOps(channel: _folder),
      );

  test('the saved uri opens that exact file, not a similar name or the same name in a subfolder', () async {
    await result().open(_uri);
    final open = opened.where((c) => c.method == 'open' || c.method == 'openFromFolder').toList();
    expect(open.single.method, 'open');
    expect((open.single.arguments as Map)['name'], 'Houseplant Care.docx');
  });

  test('the same name in a subfolder opens only for its own uri', () async {
    final found = await result().find(_uri.replaceFirst('Haley%2FHouseplant', 'Haley%2FNotes%2FHouseplant'));
    expect(found.file?.path, 'Notes/Houseplant Care.docx');
  });

  test('a plain file name from the news opens through the document reader', () async {
    await result().open('Plan.txt');
    final open = opened.where((c) => c.method == 'openFromFolder').single;
    expect((open.arguments as Map)['name'], 'Plan.txt');
  });

  test('near names, paths that climb out and gone files open nothing', () async {
    final r = result();
    for (final id in ['Houseplant Care', 'Houseplant', '../Plan.txt', 'Notes/Plan.txt', '', 'Gone.docx',
        'content://x/document/primary%3AHaley%2F..%2FPlan.txt']) {
      final out = await r.open(id);
      expect(out, isA<DocFailed>(), reason: id);
    }
    expect(opened.where((c) => c.method == 'open' || c.method == 'openFromFolder'), isEmpty);
    expect((await r.open('Gone.docx')).spoken, 'That document is no longer in your Haley folder.');
  });

  test('two files that fit equally open neither', () async {
    files.add({'path': 'Plan.txt', 'name': 'Plan.txt', 'directory': false, 'size': 1});
    final out = await result().open('Plan.txt');
    expect(out.spoken, contains('opened neither'));
  });

  test('details give the name, folder and size', () async {
    final d = await result().details(_uri);
    expect(d.title, 'Houseplant Care.docx');
    expect(d.body, 'Folder: your Haley folder\nSize: 2.1 KB');
    final sub = await result().details(_uri.replaceFirst('Haley%2FHouseplant', 'Haley%2FNotes%2FHouseplant'));
    expect(sub.body, 'Folder: Notes\nSize: 99 bytes');
  });
}