import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_folder_ops.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/routine_dispatch.dart' show ConfirmationSource;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/folder');
  final calls = <MethodCall>[];
  var now = DateTime(2026, 12, 6, 4);

  setUp(() {
    calls.clear();
    now = DateTime(2026, 12, 6, 4);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'listTree') {
        return {
          'items': [
            {'path': 'Archive', 'directory': true, 'size': 0, 'writeKey': 'a' * 64},
            {'path': 'Archive/old budget.xlsx', 'directory': false, 'size': 10, 'writeKey': 'b' * 64},
            {'path': 'Budget 2025.xlsx', 'directory': false, 'size': 20, 'writeKey': 'c' * 64},
            {'path': 'notes.txt', 'directory': false, 'size': 5, 'writeKey': 'd' * 64},
            {'path': 'Taxes', 'directory': true, 'size': 0, 'writeKey': 'a' * 64},
          ],
          'receiptTree': 'fixture', 'receiptGeneration': 11, 'receiptWritable': true,
          'total': 5,
          'more': false,
        };
      }
      return {'status': 'OK'};
    });
  });

  HaleyFolderOps ops() => HaleyFolderOps(channel: channel, clock: () => now);
  int writes() => calls.where((c) => c.method != 'listTree').length;

  test('listing is described with a real count, folders included', () async {
    final r = await ops().list();
    expect(r.listing!.total, 5);
    final said = HaleyFolderOps.describe(r.listing!);
    expect(said, contains('3 files and 2 folders'));
    expect(said, contains('Archive/old budget.xlsx'));
  });

  test('names are matched from the listing, never guessed', () {
    final l = FolderListing(const [
      FolderEntry('Budget 2025.xlsx'),
      FolderEntry('Archive', directory: true),
      FolderEntry('Archive/Budget 2025.xlsx'),
    ], 3);
    expect(HaleyFolderOps.find(l, 'archive', directory: true).hit?.path, 'Archive');
    expect(HaleyFolderOps.find(l, 'budget 2025').ask, contains('More than one'));
    expect(HaleyFolderOps.find(l, 'Archive/Budget 2025.xlsx').hit?.path, 'Archive/Budget 2025.xlsx');
    expect(HaleyFolderOps.find(l, 'payroll').ask, contains('could not find'));
  });

  test('rename reads back, keeps the extension and runs only on the owner yes', () async {
    final o = ops();
    final r = await o.prepareRename('budget 2025', 'Budget 2026');
    expect(r.waitForOwner, isTrue);
    expect(r.spoken, contains('"Budget 2026.xlsx"'));
    expect(writes(), 0);
    final done = await o.ownerReply('yes rename it', yes: (t) => HaleyDocumentTools.isOwnerYesTo(t, {'rename'}), no: HaleyDocumentTools.isOwnerNo);
    expect(done!.ok, isTrue);
    final call = calls.last;
    expect(call.method, 'applyBatchStep');
    expect(call.arguments, {'path': 'Budget 2025.xlsx', 'to': 'Budget 2026.xlsx', 'op': 'renamePath', 'sourceKey': 'c' * 64, 'expectTree': 'fixture', 'expectGeneration': 11});
  });

  test('a no, an unrelated reply or an expired read-back changes nothing', () async {
    final o = ops();
    await o.prepareDelete('notes');
    expect((await o.ownerReply('no', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo))!.spoken, contains('left it alone'));
    await o.prepareDelete('notes');
    expect(await o.ownerReply('what time is it', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo), isNull);
    expect(await o.ownerReply('yes', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo), isNull);
    await o.prepareDelete('notes');
    now = now.add(const Duration(minutes: 3));
    expect(o.hasPending, isFalse);
    expect(writes(), 0);
  });

  test('delete says it cannot be undone; move and copy name the target folder', () async {
    final o = ops();
    expect((await o.prepareDelete('notes.txt')).spoken, contains('cannot be undone'));
    final move = await o.prepareTransfer('notes', 'taxes', move: true);
    expect(move.spoken, contains('the Taxes folder'));
    expect((await o.ownerReply('ok', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo))!.ok, isTrue);
    expect(calls.last.arguments, {'path': 'notes.txt', 'toFolder': 'Taxes', 'op': 'movePath', 'sourceKey': 'd' * 64, 'destKey': 'a' * 64, 'expectTree': 'fixture', 'expectGeneration': 11});
    final copy = await o.prepareTransfer('old budget', 'main', move: false);
    expect(copy.spoken, contains('The original stays'));
    expect((await o.prepareTransfer('notes', 'main', move: true)).spoken, contains('already in'));
  });

  test('blank spreadsheet: refuses a clash, otherwise writes a valid empty xlsx after yes', () async {
    final o = ops();
    expect((await o.prepareNewSheet('Budget 2025')).spoken, contains('already exists'));
    final r = await o.prepareNewSheet('groceries', inFolder: 'archive');
    expect(r.spoken, contains('"groceries.xlsx" in the Archive folder'));
    await o.ownerReply('yes', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo);
    final call = calls.last;
    expect(call.method, 'createFile');
    final args = call.arguments as Map;
    expect(args['name'], 'groceries.xlsx');
    expect(args['folder'], 'Archive');
    expect(args['mime'], HaleyFolderOps.xlsxMime);
    final bytes = args['bytes'] as Uint8List;
    expect(bytes.sublist(0, 4), [0x50, 0x4b, 0x03, 0x04]);
    final text = latin1.decode(bytes);
    for (final part in ['[Content_Types].xml', '_rels/.rels', 'xl/workbook.xml', 'xl/worksheets/sheet1.xml']) {
      expect(text, contains(part));
    }
  });

  test('a new text file holds the words said, after a yes, and never takes the place of another', () async {
    FileRequest? ask(String t) => FileRequest.parse(t);
    final r = ask('create a file called groceries that says milk and eggs')!;
    expect((r.op, r.path, r.query), ('newtext', 'groceries', 'milk and eggs'));
    expect(ask('make a file')!.path, '');
    expect(ask('create a file called report.pdf'), isNull);
    for (final t in const ['list the files in my download folder', 'files in download', 'show the files in downloads', 'what files are in my downloads']) {
      expect((ask(t)?.op, ask(t)?.path), ('list', 'Download'), reason: t);
    }
    for (final t in const ['write me a song about rain', 'make a download', 'create a document about cats', 'download instagram']) {
      expect(ask(t), isNull, reason: t);
    }
    final o = ops();
    expect((await o.prepareNewText('notes', 'hi')).spoken, contains('already exists'));
    expect((await o.prepareNewText('', '')).ok, isFalse);
    expect((await o.prepareNewText('groceries', 'milk and eggs')).spoken, 'Make a file called "groceries.txt" in the main Haley folder that says "milk and eggs"? Say yes to make it.');
    expect(calls.where((c) => c.method == 'createFile'), isEmpty);
    expect((await o.ownerReply('yes', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo))!.spoken, 'Made groceries.txt in the main Haley folder.');
    expect(utf8.decode((calls.last.arguments as Map)['bytes'] as Uint8List), 'milk and eggs');
  });

  test('a tap or a voice yes counts; anything else does not', () async {
    final o = ops();
    await o.prepareNewFolder('Receipts');
    expect(o.hasPending, isTrue);
    final r = await o.confirm('wrong-token', ConfirmationSource.onScreenTap);
    expect(r.ok, isFalse);
    expect(writes(), 0);
  });

  test('planner sees the new actions and every one has a skill', () {
    for (final a in ['doc_capture', 'folder_list', 'file_rename', 'file_copy', 'file_move', 'file_delete', 'folder_create', 'sheet_create']) {
      expect(TaskStep.supportedActions, contains(a));
      expect(HaleyDocumentTools.actions, contains(a));
      expect(HaleyDocumentTools.prompt, contains('- $a '));
      expect(HaleySkillBook.all.any((s) => s.actions.contains(a)), isTrue, reason: a);
    }
    expect(HaleyDocumentTools.folderGoal('rename the budget file to budget 2026'), isTrue);
    expect(HaleyDocumentTools.folderGoal('what is in my archive folder'), isTrue);
    expect(HaleyDocumentTools.folderGoal('make a new spreadsheet called groceries'), isTrue);
    expect(HaleyDocumentTools.folderGoal('what is the weather'), isFalse);
    expect(HaleySkillBook.match('make a new spreadsheet called groceries')?.id, 'sheet.new');
    expect(HaleySkillBook.match('move this file to archive')?.id, 'doc.folder_ops');
    expect(HaleySkillBook.match('delete the old draft file')?.id, 'file.delete');
  });
}
