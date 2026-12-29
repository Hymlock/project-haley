import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_batch_files.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_folder_ops.dart';
import 'package:private_agent/services/haley_skill_book.dart';

FolderEntry f(String p, [int size = 10]) => FolderEntry(p, size: size);
FolderEntry d(String p) => FolderEntry(p, directory: true);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/batch');
  final calls = <MethodCall>[];
  var tree = <FolderEntry>[];
  var fail = <String, String>{};
  var receipt = true;
  var folderTaken = false;
  final createdKey = 'e' * 64;

  final holiday = [
    d('Holiday'),
    f('Holiday/IMG_10.jpg'), f('Holiday/IMG_2.jpg'), f('Holiday/IMG_1.jpg'),
    f('Holiday/notes.txt'), f('Holiday/clip.mp4'),
    d('Taxes'), f('Taxes/2025.pdf'),
    f('a.pdf'), f('b.PDF'), f('song.mp3'), f('song (1).mp3'), f('song copy.mp3', 99), f('readme'),
  ];

  setUp(() {
    calls.clear();
    tree = holiday;
    fail = {};
    receipt = true;
    folderTaken = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'listTree') {
        return {
          if (receipt) 'receiptTree': 'content://test/tree/owner',
          if (receipt) 'receiptGeneration': 6,
          if (receipt) 'receiptWritable': true,
          'items': [for (final e in tree) {
            'path': e.path, 'directory': e.directory, 'size': e.size,
            if (receipt) 'writeKey': tree.indexOf(e).toRadixString(16).padLeft(64, '0'),
          }],
          'total': tree.length,
          'more': false,
        };
      }
      final args = call.arguments as Map;
      final path = args['path'];
      if (args['op'] == 'createFolder') {
        return folderTaken ? {'status': 'NAME_TAKEN'} : {'status': 'OK', 'folderKey': createdKey};
      }
      return {'status': fail[path] ?? 'OK'};
    });
  });

  FolderListing listing() => FolderListing(tree, tree.length);
  HaleyFolderOps ops() => HaleyFolderOps(channel: channel);
  List<MethodCall> writes() => calls.where((c) => c.method != 'listTree').toList();
  Future<FolderResult?> yes(HaleyFolderOps o) =>
      o.ownerReply('yes', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo);

  test('picks files by kind, extension, glob and words, in natural order, not recursive', () {
    final l = listing();
    expect(HaleyBatchFiles.select(l, 'Holiday', 'photos').map((e) => e.name), ['IMG_1.jpg', 'IMG_2.jpg', 'IMG_10.jpg']);
    expect(HaleyBatchFiles.select(l, '', 'all the pdfs').map((e) => e.name), ['a.pdf', 'b.PDF']);
    expect(HaleyBatchFiles.select(l, '', '*.mp3'), hasLength(3));
    expect(HaleyBatchFiles.select(l, 'Holiday', 'img'), hasLength(3));
    expect(HaleyBatchFiles.select(l, '', 'all'), hasLength(6), reason: 'Taxes/2025.pdf is in a subfolder');
  });

  test('rename by a numbered name keeps extensions and reads back examples', () {
    final p = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.rename, folder: 'Holiday', match: 'photos', name: 'Beach day'));
    expect(p.ok, isTrue);
    expect([for (final s in p.steps) s.to], ['Beach day 01.jpg', 'Beach day 02.jpg', 'Beach day 03.jpg']);
    expect(p.steps.first.args, {'path': 'Holiday/IMG_1.jpg', 'to': 'Beach day 01.jpg'});
    expect(p.spoken, startsWith('Rename 3 files in the Holiday folder, for example IMG_1.jpg to Beach day 01.jpg'));
    expect(p.spoken, endsWith('Say yes to rename all 3.'));
  });

  test('replace, case, prefix and suffix', () {
    String one(BatchSpec s) => HaleyBatchFiles.newName(s, 'IMG_1 beach.jpg', 0, 1);
    expect(one(const BatchSpec(BatchOp.rename, replace: 'img_', replaceWith: 'Photo ')), 'Photo 1 beach.jpg');
    expect(one(const BatchSpec(BatchOp.rename, letterCase: 'title')), 'Img_1 Beach.jpg');
    expect(one(const BatchSpec(BatchOp.rename, letterCase: 'lower', prefix: '2026 ')), '2026 img_1 beach.jpg');
    expect(one(const BatchSpec(BatchOp.rename, suffix: ' (sent)')), 'IMG_1 beach (sent).jpg');
  });

  test('a clash refuses the whole batch before anything changes', () {
    tree = [f('a.txt'), f('b.txt'), f('A.TXT.bak')];
    final same = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.rename, match: 'txt', replace: 'b', replaceWith: 'a'));
    expect(same.ok, isFalse);
    expect(same.spoken, contains('already the name of another file'));
    tree = [f('one.txt'), f('two.txt')];
    final both = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.rename, match: 'txt', replace: 'one', replaceWith: 'two'));
    expect(both.spoken, contains('already the name'));
    tree = [f('x1.txt'), f('x2.txt'), f('y.txt')];
    final taken = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.rename, match: 'x', name: 'y'));
    expect(taken.ok, isTrue, reason: '"y 01.txt" is free');
    final toY = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.rename, match: 'x1', replace: 'x1', replaceWith: 'y'));
    expect(toY.spoken, contains('already in your Haley folder'));
  });

  test('nothing matching, too many, or no change: says so plainly', () {
    expect(HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.delete, match: 'videos')).spoken, 'I found no files matching "videos" in your Haley folder.');
    tree = [for (var i = 0; i < 301; i++) f('p$i.jpg')];
    expect(HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.delete)).spoken, contains('at most 300'));
    tree = [f('a.txt')];
    expect(HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.rename, letterCase: 'lower')).spoken, contains('would not change'));
  });

  test('sort by type makes missing folders, then moves; unknown kinds stay', () {
    final p = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.sort, folder: 'Holiday'));
    expect(p.steps.first.method, 'createFolder');
    expect(p.steps.where((s) => s.method == 'createFolder').map((s) => s.args['name']), ['Videos', 'Pictures', 'Documents']);
    expect(p.steps.where((s) => s.method == 'movePath').map((s) => s.args['toFolder']).toSet(), {'Holiday/Pictures', 'Holiday/Documents', 'Holiday/Videos'});
    expect(p.spoken, contains('3 into Pictures'));
    final top = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.sort));
    expect(top.spoken, contains('1 file I will leave'), reason: 'readme has no type');
  });

  test('duplicates are set aside in a Duplicates folder, never deleted', () {
    final p = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.dedupe));
    expect(p.steps.map((s) => s.method), ['createFolder', 'movePath']);
    expect(p.steps.last.args, {'path': 'song (1).mp3', 'toFolder': 'Duplicates'});
    expect(p.spoken, contains('1 likely duplicate'));
    expect(p.spoken, contains('Nothing is deleted'));
    expect(p.steps.any((s) => s.method == 'deletePath'), isFalse);
  });

  test('move skips files already in the destination and says so', () {
    tree = [d('Taxes'), f('Taxes/a.pdf'), f('a.pdf'), f('b.pdf')];
    final p = HaleyBatchFiles.plan(listing(), const BatchSpec(BatchOp.move, match: 'pdfs', toFolder: 'Taxes'));
    expect(p.steps.single.args, {'path': 'b.pdf', 'toFolder': 'Taxes'});
    expect(p.spoken, contains('1 file with the same name is already there'));
  });

  group('through the folder tools', () {
    test('one read-back, nothing written until yes, then every rename runs', () async {
      final o = ops();
      final r = await o.prepareBatch(const BatchSpec(BatchOp.rename, match: 'photos', name: 'Beach'), folder: 'holiday');
      expect(r.waitForOwner, isTrue);
      expect(writes(), isEmpty);
      final done = await yes(o);
      expect(done!.spoken, 'Renamed 3 files.');
      expect(writes().map((c) => c.method), everyElement('applyBatchStep'));
      expect(writes().map((c) => (c.arguments as Map)['op']), everyElement('renamePath'));
      expect(writes().map((c) => (c.arguments as Map)['expectGeneration']), everyElement(6));
      expect(writes().map((c) => (c.arguments as Map)['sourceKey']).toSet(), hasLength(3));
      expect(writes(), hasLength(3));
    });

    test('missing receipt and punctuation-only selectors cannot silently target all', () async {
      receipt = false;
      final o = ops();
      final r = await o.prepareBatch(const BatchSpec(BatchOp.delete, match: 'pdfs'));
      expect(r.waitForOwner, isFalse);
      expect(await yes(o), isNull);
      expect(writes(), isEmpty);
      expect(HaleyBatchFiles.select(listing(), '', '…'), isEmpty);
    });

    test('a replaced target stops before acting on the next file', () async {
      final o = ops();
      await o.prepareBatch(const BatchSpec(BatchOp.move, match: 'pdfs'), toFolder: 'taxes');
      fail = {'a.pdf': 'STALE_SELECTION'};
      final done = await yes(o);
      expect(done!.ok, isFalse);
      expect(done.spoken, contains('reviewed file or folder changed'));
      expect(writes(), hasLength(1));
      final args = writes().single.arguments as Map;
      expect(args['destKey'], tree.indexWhere((e) => e.path == 'Taxes').toRadixString(16).padLeft(64, '0'));
    });

    test('a partial move reports the extra copy and stops', () async {
      final o = ops();
      await o.prepareBatch(const BatchSpec(BatchOp.move, match: 'pdfs'), toFolder: 'taxes');
      fail = {'a.pdf': 'COPIED_NOT_REMOVED'};
      final done = await yes(o);
      expect(done!.ok, isFalse);
      expect(done.spoken, contains('in both places'));
      expect(done.spoken, isNot(contains('Nothing was changed')));
      expect(writes(), hasLength(1));
    });

    test('sort uses the identity of the folder it created, or stops on a new clash', () async {
      final o = ops();
      await o.prepareBatch(const BatchSpec(BatchOp.sort), folder: 'Holiday');
      expect((await yes(o))!.ok, isTrue);
      final move = writes().firstWhere((c) => (c.arguments as Map)['op'] == 'movePath');
      expect((move.arguments as Map)['destKey'], createdKey);
      calls.clear();
      await o.prepareBatch(const BatchSpec(BatchOp.sort), folder: 'Holiday');
      folderTaken = true;
      expect((await yes(o))!.ok, isFalse);
      expect(writes(), hasLength(1));
    });

    test('a no changes nothing; a later yes does nothing either', () async {
      final o = ops();
      await o.prepareBatch(const BatchSpec(BatchOp.delete, match: 'pdfs'));
      expect((await o.ownerReply('no', yes: HaleyDocumentTools.isOwnerYes, no: HaleyDocumentTools.isOwnerNo))!.spoken, contains('left it alone'));
      expect(await yes(o), isNull);
      expect(writes(), isEmpty);
    });

    test('stops at the first refusal and says how far it got', () async {
      fail = {'Holiday/IMG_2.jpg': 'NOT_FOUND'};
      final o = ops();
      await o.prepareBatch(const BatchSpec(BatchOp.rename, match: 'photos', name: 'Beach'), folder: 'Holiday');
      final done = await yes(o);
      expect(done!.ok, isFalse);
      expect(done.spoken, startsWith('Renamed 1 of 3, then stopped: IMG_2.jpg: I could not find IMG_2.jpg any more.'));
      expect(done.spoken, endsWith('The other 2 are unchanged.'));
      expect(writes(), hasLength(2));
    });

    test('folders come from the real listing; a missing one is asked about', () async {
      final r = await ops().prepareBatch(const BatchSpec(BatchOp.move, match: 'pdfs'), toFolder: 'receipts');
      expect(r.spoken, contains('could not find a folder called "receipts"'));
      final ok = await ops().prepareBatch(const BatchSpec(BatchOp.move, match: 'pdfs'), toFolder: 'taxes');
      expect(ok.spoken, startsWith('Move 2 files from your Haley folder to the Taxes folder'));
    });

    test('the planner action reaches the batch read-back; convert is declined honestly', () async {
      final tools = HaleyDocumentTools(null, ops());
      final r = await tools.run(const TaskStep(action: 'file_batch', params: {'op': 'sort', 'folder': 'Holiday'}));
      expect(r.waitForOwner, isTrue);
      expect(r.note, startsWith('Sort 5 files in the Holiday folder by type'));
      final c = await tools.run(const TaskStep(action: 'file_batch', params: {'op': 'convert'}));
      expect(c.ok, isFalse);
      expect(c.note, contains('cannot convert many files'));
      expect(TaskStep.supportedActions, contains('file_batch'));
    });
  });

  test('voice goals reach the folder tools and the skill book', () {
    for (final t in ['rename all the photos in holiday to beach day', 'sort my haley folder by type', 'find duplicate files in downloads', 'move all the pdfs to taxes']) {
      expect(HaleyDocumentTools.folderGoal(t), isTrue, reason: t);
      expect(HaleySkillBook.match(t)?.id, 'doc.batch_files', reason: t);
    }
    expect(HaleySkillBook.match('rename the budget file to budget 2026')?.id, 'doc.folder_ops');
  });
}
