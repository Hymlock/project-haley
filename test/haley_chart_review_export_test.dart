import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/routine_dispatch.dart'
    show ConfirmationSource;

const _doc = MethodChannel('test/chart-review-export');
const _folder = MethodChannel('test/chart-review-folder');
const _firstTree = 'content://fixture/tree/first';
const _secondTree = 'content://fixture/tree/second';
final _sha = '7a' * 32;
const _id = 'synthetic-receipt';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late HaleyDocumentWorkspace ws;
  late List<Map<Object?, Object?>> exports;
  late String nativeStatus;
  late String? tree;
  late int generation;
  late int writes;
  Completer<void>? currentEntered;
  Completer<void>? releaseCurrent;

  setUp(() async {
    exports = [];
    nativeStatus = 'OK';
    tree = _firstTree;
    generation = 10;
    writes = 0;
    messenger.setMockMethodCallHandler(_folder, (call) async {
      expect(call.method, 'currentTree');
      return tree == null
          ? {'status': 'FOLDER_REQUIRED'}
          : {'status': 'OK', 'tree': tree, 'generation': generation};
    });
    currentEntered = releaseCurrent = null;
    messenger.setMockMethodCallHandler(_doc, (call) async {
      switch (call.method) {
        case 'current':
          final release = releaseCurrent;
          if (release != null && !currentEntered!.isCompleted) {
            currentEntered!.complete();
            await release.future;
          }
          return {'status': 'OK', 'captureId': _id, 'sha256': _sha};
        case 'read':
          return {
            'status': 'OK',
            'captureId': _id,
            'captureSha256': _sha,
            'rows': [
              for (final row in [
                ['Item', 'Cost'],
                ['Tea', '4'],
                ['Bread', '7'],
              ])
                [
                  for (final cell in row) {'text': cell, 'confidence': 0.99},
                ],
            ],
          };
        case 'exportFile':
          final options = (call.arguments as Map).cast<Object?, Object?>();
          exports.add(options);
          if (nativeStatus != 'OK') return {'status': nativeStatus};
          if (options['expectTree'] != null &&
              (options['expectTree'] != tree || options['expectGeneration'] != generation)) {
            return {'status': 'FOLDER_CHANGED'};
          }
          writes++;
          return {'status': 'OK', 'name': 'Reviewed Receipt (2).png'};
        default:
          return null;
      }
    });
    ws = HaleyDocumentWorkspace(document: _doc, folder: _folder);
    ws.adopt({
      'status': 'OK',
      'kind': 'image/jpeg',
      'name': 'Reviewed Receipt.jpg',
      'captureId': _id,
      'sha256': _sha,
    });
    expect(await ws.read(), isA<DocDone>());
    expect(ws.chart, isNotNull);
  });

  tearDown(() {
    ws.dispose();
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
  });

  test('a chart needs a writable folder before it can ask for save approval', () async {
    tree = null;
    final result = await ws.prepareNewSave('png');
    expect(result, isA<DocFailed>());
    expect(result.spoken, contains('Permissions'));
    expect(exports, isEmpty);
  });

  for (final changedTree in [false, true]) {
    test('a chart approval must not follow a changed folder grant (tree=$changedTree)', () async {
      final approval = await ws.prepareNewSave('png') as DocConfirm;
      if (changedTree) tree = _secondTree;
      generation++;
      final result = await ws.confirm(approval.token, ConfirmationSource.onScreenTap);
      expect(result, isA<DocFailed>());
      expect(result.spoken, contains('folder changed'));
      expect(writes, 0);
      expect(exports.single, containsPair('expectTree', _firstTree));
      expect(exports.single, containsPair('expectGeneration', 10));
    });
  }

  test('chart export never moves forward after the owner took control', () async {
    final approval = (await ws.prepareNewSave('png')) as DocConfirm;
    currentEntered = Completer<void>();
    releaseCurrent = Completer<void>();
    final save = ws.confirm(approval.token, ConfirmationSource.onScreenTap);
    await currentEntered!.future;
    ws.takeOver();
    await ws.resume();
    releaseCurrent!.complete();
    expect(await save, isA<DocFailed>());
    expect(exports, isEmpty);
  });

  test('chart edits invalidate the prior review even with the same capture', () async {
    final approval = (await ws.prepareNewSave('png')) as DocConfirm;
    expect(await ws.editCell(1, 1, '14', owner: true), isA<DocDone>());
    expect(await ws.confirm(approval.token, ConfirmationSource.onScreenTap),
        isA<DocFailed>());
    expect(exports, isEmpty);
  });

  for (final entry in {
    'FOLDER_REQUIRED': 'Choose a folder for Haley in Permissions first.',
    'REVOKED': 'Choose a folder for Haley in Permissions first.',
    'NO_WRITE_SCOPE': 'Choose a folder for Haley in Permissions first.',
    'LOCKED': 'Unlock the phone so I can save.',
  }.entries) {
    test('chart export reports native ${entry.key} without claiming a save', () async {
      nativeStatus = entry.key;
      final approval = (await ws.prepareNewSave('png')) as DocConfirm;
      expect(exports, isEmpty);
      final result = await ws.confirm(approval.token, ConfirmationSource.onScreenTap);
      expect(result, isA<DocFailed>());
      expect(result.spoken, entry.value);
      expect(exports, hasLength(1));
    });
  }

  test('only a fresh owner yes submits a real PNG and reports the actual filename', () async {
    final first = (await ws.prepareNewSave('png')) as DocConfirm;
    expect(await ws.confirm(first.token, ConfirmationSource.modelOrContent),
        isA<DocFailed>());
    expect(exports, isEmpty);
    final confirmed = (await ws.prepareNewSave('png')) as DocConfirm;
    final outcome = await ws.confirm(confirmed.token, ConfirmationSource.dedicatedConfirmTurn);
    expect(outcome, isA<DocDone>());
    expect(outcome.spoken, contains('Reviewed Receipt (2).png'));
    final args = exports.single;
    expect(args['format'], 'png');
    expect((args['bytes'] as Uint8List).take(8).toList(),
        [137, 80, 78, 71, 13, 10, 26, 10]);
    expect(await ws.confirm(confirmed.token, ConfirmationSource.dedicatedConfirmTurn),
        isA<DocFailed>());
    expect(exports, hasLength(1));
  });
}
