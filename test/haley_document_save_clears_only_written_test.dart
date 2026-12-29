// Dec 29: with a table and its text both open, a .csv save cleared the unsaved mark for
// text it never wrote (and a .txt save for table edits). A save clears only what it wrote.
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/routine_dispatch.dart' show ConfirmationSource;

const _doc = MethodChannel('test/clears-doc');
const _folder = MethodChannel('test/clears-folder');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final formats = <String>[];
  setUp(() {
    formats.clear();
    messenger.setMockMethodCallHandler(_doc, (call) async {
      if (call.method == 'reset') return null;
      if (call.method == 'exportFile') {
        final a = call.arguments as Map;
        expect(a['bytes'], isA<Uint8List>());
        formats.add(a['format'] as String);
        return {'status': 'OK', 'name': 'Stock copy'};
      }
      return {'status': 'OK', 'captureId': 'c1', 'sha256': 'a' * 64, 'kind': 'text/csv', 'name': 'Stock.csv', 'text': 'Fruit,Count\nApples,3\nPears,5'};
    });
    messenger.setMockMethodCallHandler(_folder, (call) async => switch (call.method) {
          'currentTree' => {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1},
          _ => {'status': 'OK', 'items': []},
        });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
  });

  Future<HaleyDocumentWorkspace> opened() async {
    final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder);
    await ws.open(fromFolder: 'Stock.csv');
    expect(ws.saveFormats, contains('csv'));
    expect(ws.saveFormats, contains('txt'));
    return ws;
  }

  Future<void> save(HaleyDocumentWorkspace ws, String format) async {
    final ready = await ws.prepareNewSave(format, owner: true);
    expect(ready, isA<DocConfirm>(), reason: ready.spoken);
    expect(await ws.confirm((ready as DocConfirm).token, ConfirmationSource.onScreenTap), isA<DocDone>());
  }

  test('text typed, then the table saved: the text is still unsaved; saving it as .txt clears it', () async {
    final ws = await opened();
    expect(ws.editText('Fruit,Count\nApples,3\nPears,5\nNote: plums next', owner: true), isA<DocDone>());
    await save(ws, 'csv');
    expect(ws.unsavedWork, isTrue, reason: 'the .csv never wrote the typed note');
    await save(ws, 'txt');
    expect(ws.unsavedWork, isFalse);
  });

  test('a cell edited, then the text saved: the table is still unsaved; .csv clears it', () async {
    final ws = await opened();
    expect(await ws.editCell(1, 1, '4', owner: true), isA<DocOutcome>());
    expect(ws.unsavedWork, isTrue);
    await save(ws, 'txt');
    expect(ws.unsavedWork, isTrue, reason: 'the .txt never wrote the cell');
    await save(ws, 'csv');
    expect(ws.unsavedWork, isFalse);
    expect(formats, ['txt', 'csv']);
  });
}
