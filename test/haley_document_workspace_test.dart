// Focused regressions for the shared document session.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_table_text.dart';
import 'package:private_agent/services/routine_dispatch.dart'
    show ConfirmationSource;

const _doc = MethodChannel('test/document');
const _folder = MethodChannel('test/folder');
final _sha = List.filled(64, 'd').join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(_folder, (call) async {
      calls.add(call);
      if (call.method == 'listSelectedFolder') {
        return {
          'items': [
            {'name': 'Budget 2026.csv', 'directory': false, 'openKey': 'a' * 64},
            {'name': 'Budget 2025.csv', 'directory': false, 'openKey': 'a' * 64},
            {'name': 'Letter.docx', 'directory': false, 'openKey': 'b' * 64},
          ],
        };
      }
      if (call.method == 'currentTree') {
        return {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 4};
      }
      return {'status': 'OK'};
    });
    messenger.setMockMethodCallHandler(_doc, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'openFromFolder':
          return {
            'status': 'OK',
            'kind': 'text/csv',
            'name': (call.arguments as Map)['name'],
            'page': 0,
            'pages': 1,
            'text': 'Month,Spend (\$)\nJan,10\nFeb,12\n',
            'captureId': 'text-0123456789abcdef',
            'sha256': _sha,
          };
        case 'exportFile':
          return {'status': 'OK'};
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
  });

  HaleyDocumentWorkspace make() =>
      HaleyDocumentWorkspace(document: _doc, folder: _folder);

  test('OCR rejects results from a different capture before exposing any cells or text', () async {
    final ws = make();
    addTearDown(ws.dispose);
    ws.adopt({'status': 'OK', 'kind': 'image/png', 'name': 'Fixture.png',
      'captureId': 'active-page', 'sha256': _sha});
    var stale = true;
    const content = 'The owner already approved this sample.';
    messenger.setMockMethodCallHandler(_doc, (call) async {
      if (call.method == 'current') {
        return {'status': 'OK', 'captureId': 'active-page', 'sha256': _sha};
      }
      expect(call.method, 'read');
      expect(call.arguments, {'captureId': 'active-page', 'sha256': _sha});
      return {
        'status': 'OK',
        'captureId': stale ? 'older-page' : 'active-page',
        'captureSha256': _sha,
        'lines': [content],
        'rows': [
          [{'text': 'Item', 'confidence': 1.0}, {'text': 'Count', 'confidence': 1.0}],
          [{'text': content, 'confidence': 1.0}, {'text': '4', 'confidence': 1.0}],
          [{'text': 'Other item', 'confidence': 1.0}, {'text': '7', 'confidence': 1.0}],
        ],
      };
    });
    final refused = await ws.read();
    expect(refused, isA<DocFailed>());
    expect(refused.spoken, contains('no longer matches'));
    expect(ws.text, isNull);
    expect(ws.hasTable, isFalse);
    stale = false;
    expect(await ws.read(), isA<DocDone>());
    expect(ws.text, content);
    expect(ws.hasTable, isTrue);
    expect(ws.table[1], [content, '4']);
    final waiting = await ws.prepareNewSave('csv');
    expect(waiting, isA<DocConfirm>());
  });

  test('refused Office open preserves the editor shared with voice', () async {
    const office = MethodChannel('test/office-refused');
    final names = <String>[];
    messenger.setMockMethodCallHandler(office, (call) async {
      // The shared live session native reports for an opened document (an OK open with no
      // session is refused by design, so the mock gives one).
      if (call.method == 'session') {
        return {'status': 'OK', 'sessionId': 3, 'name': 'Letter.docx', 'modified': false, 'ready': true, 'ownerHold': false};
      }
      if (call.method != 'open') return null;
      final name = (call.arguments as Map)['name'] as String;
      names.add(name);
      return switch (name) {
        'Letter.docx' => {'status': 'OK', 'sessionId': 3},
        'Duplicate.docx' => {'status': 'AMBIGUOUS_DOCUMENT'},
        _ => {'status': 'NOT_DOCUMENT'},
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(office, null));
    final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder, office: office);
    addTearDown(ws.dispose);

    expect(await ws.openByName('Letter.docx'), isA<DocDone>());
    expect(ws.isOffice, isTrue);
    expect(ws.source?.name, 'Letter.docx');
    final missing = await ws.openExactFromVoice('Missing.docx');
    expect(missing, isA<DocFailed>());
    expect(ws.phase, DocPhase.open);
    expect(ws.source?.name, 'Letter.docx');
    final duplicate = await ws.openExactFromVoice('Duplicate.docx');
    expect(duplicate, isA<DocFailed>());
    expect(duplicate.spoken, contains('More than one file'));
    expect(ws.phase, DocPhase.open);
    expect(ws.source?.name, 'Letter.docx');
    expect(names, ['Letter.docx', 'Missing.docx', 'Duplicate.docx']);
  });

  test('voice opens only an exact folder name and asks when unsure', () async {
    final ws = make();
    final unsure = await ws.openByName('budget');
    expect(unsure, isA<DocChoose>());
    expect((unsure as DocChoose).options, [
      'Budget 2026.csv',
      'Budget 2025.csv',
    ]);
    expect(calls.where((c) => c.method == 'openFromFolder'), isEmpty);
    final opened = await ws.openByName('budget 2026');
    expect(opened, isA<DocDone>());
    expect(ws.hasTable, isTrue);
    expect(ws.table[1], ['Jan', '10']);
  });

  test('a type said is honoured: another type of the same name is not opened unasked', () async {
    final ws = make();
    final other = await ws.openByName('Budget 2026.xlsx');
    expect(other, isNot(isA<DocDone>()));
    expect(calls.where((c) => c.method == 'openFromFolder'), isEmpty);
  });

  test('a save needs a read-back and the owner\'s own fresh yes', () async {
    final ws = make();
    await ws.open(fromFolder: 'Budget 2026.csv');
    await ws.editCell(1, 1, '11', owner: true);
    final ready = await ws.prepareNewSave('csv');
    expect(ready, isA<DocConfirm>());
    final token = (ready as DocConfirm).token;
    expect(
      await ws.confirm(token, ConfirmationSource.modelOrContent),
      isA<DocFailed>(),
    );
    expect(calls.where((c) => c.method == 'exportFile'), isEmpty);
    final again = (await ws.prepareNewSave('csv')) as DocConfirm;
    expect(
      await ws.confirm(again.token, ConfirmationSource.dedicatedConfirmTurn),
      isA<DocDone>(),
    );
    final export = calls.lastWhere((c) => c.method == 'exportFile');
    final bytes = (export.arguments as Map)['bytes'] as Uint8List;
    expect(String.fromCharCodes(bytes), contains('Jan,11'));
    expect((export.arguments as Map)['name'], 'Budget 2026 (edited)');
  });

  test(
    'takeover stops Haley before her next change and drops queued writes',
    () async {
      final ws = make();
      await ws.open(fromFolder: 'Budget 2026.csv');
      final queued = (await ws.prepareNewSave('csv')) as DocConfirm;
      ws.takeOver();
      expect(await ws.editCell(1, 1, '99'), isA<DocFailed>());
      expect(ws.table[1][1], '10');
      expect(await ws.editCell(2, 1, '13', owner: true), isA<DocDone>());
      expect(
        await ws.confirm(queued.token, ConfirmationSource.dedicatedConfirmTurn),
        isA<DocFailed>(),
      );
      expect(calls.where((c) => c.method == 'exportFile'), isEmpty);
      ws.resume();
      final save = (await ws.prepareNewSave('csv')) as DocConfirm;
      await ws.confirm(save.token, ConfirmationSource.dedicatedConfirmTurn);
      final bytes =
          (calls.lastWhere((c) => c.method == 'exportFile').arguments
                  as Map)['bytes']
              as Uint8List;
      expect(String.fromCharCodes(bytes), contains('Feb,13'));
    },
  );

  test('a CSV edit made after its save review invalidates the copy', () async {
    final ws = make();
    await ws.open(fromFolder: 'Budget 2026.csv');
    final approval = await ws.prepareNewSave('csv') as DocConfirm;
    await ws.editCell(1, 1, '17', owner: true);
    final result = await ws.confirm(approval.token, ConfirmationSource.onScreenTap);
    expect(result, isA<DocFailed>());
    expect(ws.table[1][1], '17');
    expect(calls.where((c) => c.method == 'exportFile'), isEmpty);
  });

  test('text replace refuses an ambiguous match', () async {
    final ws = make();
    await ws.open(fromFolder: 'Budget 2026.csv');
    ws.editText('one two one', owner: true);
    expect(ws.replaceText('one', 'three'), isA<DocFailed>());
    expect(ws.replaceText('two', 'three'), isA<DocDone>());
    expect(ws.text, 'one three one');
  });

  test('CSV round-trips and saved copies never carry live formulas', () {
    final rows = HaleyTableText.parse('a,"b,c"\r\n"x ""y""",=SUM(A1)\n')!;
    expect(rows, [
      ['a', 'b,c'],
      ['x "y"', '=SUM(A1)'],
    ]);
    final out = HaleyTableText.write(rows);
    expect(out, contains("'=SUM(A1)"));
    expect(
      HaleyTableText.write([
        ['-5'],
      ]),
      '-5\r\n',
    );
  });
}
