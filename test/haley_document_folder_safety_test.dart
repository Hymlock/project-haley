// Goal 1 approved-folder safety gaps: rename, expiry, export failures and a
// missing folder grant.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/routine_dispatch.dart'
    show ConfirmationSource;

const _doc = MethodChannel('test/document-safety');
const _folder = MethodChannel('test/folder-safety');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late Object? folderList;
  late String renameStatus;
  late String exportStatus;
  late String? tree;
  late int generation;
  late int writes;
  var now = DateTime(2026, 12, 5, 12);

  setUp(() {
    calls.clear();
    now = DateTime(2026, 12, 5, 12);
    folderList = {
      'items': [
        {'name': 'Notes.txt', 'directory': false},
      ],
    };
    renameStatus = 'OK';
    exportStatus = 'OK';
    tree = 'content://synthetic/tree/approved';
    generation = 4;
    writes = 0;
    messenger.setMockMethodCallHandler(_folder, (call) async {
      calls.add(call);
      return switch (call.method) {
        'listSelectedFolder' => folderList,
        'currentTree' => tree == null ? {'status': 'FOLDER_REQUIRED'}
            : {'status': 'OK', 'tree': tree, 'generation': generation},
        'applyBatchStep' => {'status': renameStatus},
        _ => {'status': 'OK'},
      };
    });
    messenger.setMockMethodCallHandler(_doc, (call) async {
      calls.add(call);
      if (call.method != 'exportFile') return null;
      final args = call.arguments as Map;
      if (args['expectTree'] != null &&
          (args['expectTree'] != tree || args['expectGeneration'] != generation)) {
        return {'status': 'FOLDER_CHANGED'};
      }
      if (exportStatus == 'OK') writes++;
      return {'status': exportStatus, 'name': 'Reviewed copy.txt'};
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
  });

  HaleyDocumentWorkspace make() => HaleyDocumentWorkspace(
    document: _doc,
    folder: _folder,
    clock: () => now,
  );

  Iterable<MethodCall> named(String method) =>
      calls.where((c) => c.method == method);

  test('no approved folder hands off to the grant instead of guessing', () async {
    folderList = {'status': 'FOLDER_REQUIRED'};
    final out = await make().openByName('Notes');
    expect(out, isA<DocHandoff>());
    expect((out as DocHandoff).kind, 'folder');
  });

  test('a listed filename without a write receipt cannot authorize rename', () async {
    final ws = make();
    expect((await ws.documentFolderListing()).names, contains('Notes.txt'));
    final review = ws.prepareRename('Notes.txt', 'Moved.txt');
    if (review is DocConfirm) {
      await ws.confirm(review.token, ConfirmationSource.onScreenTap);
    }
    expect(named('renameInSelectedFolder'), isEmpty);
    expect(named('applyBatchStep'), isEmpty);
  });

  test('locking after review consumes approval before exporting a copy', () async {
    final ws = make();
    await ws.newDocument('Fixture', 'Private fixture words');
    final review = await ws.prepareNewSave('txt') as DocConfirm;
    final result = await runZoned(
      () => ws.confirm(review.token, ConfirmationSource.onScreenTap),
      zoneValues: {HaleyExperience.lockedZoneKey: true},
    );
    expect(result, isA<DocFailed>());
    expect(named('exportFile'), isEmpty);
    expect(named('createFile'), isEmpty);
    expect(await ws.confirm(review.token, ConfirmationSource.onScreenTap), isA<DocFailed>());
  });

  test('rename runs only on the owner yes and reports a taken name', () async {
    final ws = make();
    final syntheticKey = List.filled(64, 'a').join();
    folderList = {
      'items': [
        {'name': 'Notes.txt', 'directory': false, 'writeKey': syntheticKey},
      ],
      'receiptTree': tree,
      'receiptGeneration': generation,
      'receiptWritable': true,
    };
    final receipt = (await ws.documentFolderListing()).renameReceipts['Notes.txt'];
    expect(receipt, isNotNull);
    expect(ws.prepareRename('Other.txt', 'Old notes.txt', receipt: receipt), isA<DocFailed>());
    final ask = ws.prepareRename('Notes.txt', 'Old notes.txt', receipt: receipt) as DocConfirm;
    expect(ask.spoken, contains('Rename "Notes.txt" to "Old notes.txt"'));
    expect(
      await ws.confirm(ask.token, ConfirmationSource.modelOrContent),
      isA<DocFailed>(),
    );
    expect(named('renameInSelectedFolder'), isEmpty);
    renameStatus = 'NAME_TAKEN';
    final again = ws.prepareRename('Notes.txt', 'Old notes.txt', receipt: receipt) as DocConfirm;
    final out = await ws.confirm(again.token, ConfirmationSource.onScreenTap);
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('already exists'));
    expect(named('renameInSelectedFolder'), isEmpty);
    expect(named('applyBatchStep').single.arguments, {
      'op': 'renamePath',
      'path': 'Notes.txt',
      'to': 'Old notes.txt',
      'sourceKey': syntheticKey,
      'expectTree': tree,
      'expectGeneration': generation,
    });
    calls.clear();
    renameStatus = 'STALE_SELECTION';
    final stale = ws.prepareRename('Notes.txt', 'Old notes.txt', receipt: receipt) as DocConfirm;
    final refused = await ws.confirm(stale.token, ConfirmationSource.onScreenTap);
    expect(refused, isA<DocFailed>());
    expect(refused.spoken, contains('Nothing was renamed'));
    expect(named('applyBatchStep'), hasLength(1));
    expect(await ws.confirm(stale.token, ConfirmationSource.onScreenTap), isA<DocFailed>());
  });

  test('a read-back older than 60 seconds writes nothing', () async {
    final ws = make();
    ws.editText('Draft', owner: true);
    final ask = (await ws.prepareNewSave('txt')) as DocConfirm;
    now = now.add(const Duration(seconds: 61));
    final out = await ws.confirm(ask.token, ConfirmationSource.onScreenTap);
    expect(out.spoken, contains('expired'));
    expect(named('exportFile'), isEmpty);
  });

  test('a token is single use', () async {
    final ws = make();
    ws.editText('Draft', owner: true);
    final ask = (await ws.prepareNewSave('txt')) as DocConfirm;
    expect(
      await ws.confirm(ask.token, ConfirmationSource.onScreenTap),
      isA<DocDone>(),
    );
    expect(
      await ws.confirm(ask.token, ConfirmationSource.onScreenTap),
      isA<DocFailed>(),
    );
    expect(named('exportFile'), hasLength(1));
  });

  for (final (code, words) in [
    ('REVOKED', 'Choose a folder'),
    ('NO_WRITE_SCOPE', 'Choose a folder'),
    ('LOCKED', 'Unlock the phone'),
    ('NAME_EXHAUSTED', 'too many copies'),
    ('READBACK_MISMATCH', 'not saved'),
  ]) {
    test('export $code is reported as not saved', () async {
      exportStatus = code;
      final ws = make();
      ws.editText('Draft', owner: true);
      final ask = (await ws.prepareNewSave('txt')) as DocConfirm;
      final out = await ws.confirm(ask.token, ConfirmationSource.onScreenTap);
      expect(out, isA<DocFailed>());
      expect(out.spoken, contains(words));
      expect(out.spoken, isNot(contains('Saved')));
    });
  }

  test('a local edit needs no writable folder, but saving it does', () async {
    final ws = make();
    tree = null;
    expect(ws.editText('Reviewed local draft', owner: true), isA<DocDone>());
    expect(named('currentTree'), isEmpty);
    final save = await ws.prepareNewSave('txt');
    expect(save, isA<DocFailed>());
    expect(save.spoken, contains('Permissions'));
    expect(ws.text, 'Reviewed local draft');
    expect(named('exportFile'), isEmpty);
    expect(writes, 0);
  });

  for (final format in ['txt', 'pdf']) {
    test('changing the folder cancels the approved $format copy', () async {
      final ws = make();
      expect(ws.editText('Reviewed local draft', owner: true), isA<DocDone>());
      final approved = await ws.prepareNewSave(format) as DocConfirm;
      tree = 'content://synthetic/tree/replacement';
      generation++;
      final result = await ws.confirm(approved.token, ConfirmationSource.onScreenTap);
      expect(result, isA<DocFailed>());
      expect(result.spoken, contains('folder changed'));
      expect(ws.text, 'Reviewed local draft');
      expect(writes, 0);
      final args = named('exportFile').single.arguments as Map;
      expect(args['expectTree'], 'content://synthetic/tree/approved');
      expect(args['expectGeneration'], 4);
    });
  }

  test('nothing reviewed means nothing to save', () {
    final ws = make();
    expect(ws.saveFormats, isEmpty);
    expect(ws.prepareSave('txt'), isA<DocFailed>());
    expect(ws.prepareSave('pdf'), isA<DocFailed>());
    expect(ws.prepareSave('png'), isA<DocFailed>());
  });
}
