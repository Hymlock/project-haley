import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_shared_files.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/share_files');
  const doc = MethodChannel('test/document');
  final calls = <String>[];
  var files = <Map<String, Object>>[];

  setUp(() {
    calls.clear();
    files = [
      {'id': 'aaaaaaaaaaaa', 'name': 'receipt.pdf', 'mime': 'application/pdf', 'size': 2048, 'at': 2000, 'from': 'com.mail'},
      {'id': 'bbbbbbbbbbbb', 'name': 'cat.jpg', 'mime': 'image/jpeg', 'size': 900000, 'at': 1000},
      {'id': '../../etc', 'name': 'bad', 'mime': '', 'size': 1, 'at': 1},
    ];
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'list' => files,
        'clear' => true,
        _ => null,
      };
    });
    m.setMockMethodCallHandler(doc, (call) async {
      calls.add('doc:${call.method}:${(call.arguments as Map?)?['id']}');
      return {'status': 'NOT_READY'};
    });
  });

  test('lists shared files newest first and drops bad ids', () async {
    final s = HaleySharedFiles(channel: channel);
    final l = await s.list();
    expect(l.map((f) => f.name), ['receipt.pdf', 'cat.jpg']);
    expect(l.first.kind, SharedKind.pdf);
    expect(l.last.kind, SharedKind.picture);
    expect(l.first.readable, isTrue);
    final r = await s.answer('what did I share with you?');
    expect(r!.spoken, contains('2 files'));
    expect(r.spoken, contains('receipt.pdf'));
  });

  test('voice opens the matching kind through the document reader', () async {
    final ws = HaleyDocumentWorkspace(document: doc);
    final s = HaleySharedFiles(channel: channel, workspace: ws);
    expect(HaleySharedFiles.wants('open the picture I just shared'), isTrue);
    expect(HaleySharedFiles.wants('open the picture'), isFalse);
    await s.answer('open the picture I just shared');
    expect(calls, contains('doc:openShared:bbbbbbbbbbbb'));
    await s.answer('read what I shared');
    expect(calls, contains('doc:openShared:aaaaaaaaaaaa'));
    final cleared = await s.answer('clear the shared files');
    expect(cleared!.spoken, contains('review and confirm'));
    expect(calls, isNot(contains('clear')));
    expect(calls, isNot(contains('remove')));
    expect((await s.list()).length, 2);
    files = [];
    expect((await s.answer('read the pdf I shared'))!.spoken, contains('Nothing has been shared'));
  });

  test('wake-card inbox lists real files, distinguishes failure and does not open the app', () async {
    final service = HaleySharedFiles(channel: channel, workspace: HaleyDocumentWorkspace(document: doc));
    expect((await service.answer('show my share inbox', withoutScreen: true))!.spoken,
        contains('2 files'));
    expect((await service.answer('read the pdf I shared', withoutScreen: true))!.spoken,
        contains('Unlock the phone')); // the reader itself answers on the card now
    expect((await service.answer('clear the share inbox', withoutScreen: true))!.spoken,
        contains('I did not remove anything.'));
    expect(calls, ['list', 'list', 'readAloud', 'doc:openShared:aaaaaaaaaaaa', 'list']);

    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'DOWN'));
    expect(await service.listChecked(), isNull);
    expect((await service.answer('show my share inbox', withoutScreen: true))!.spoken,
        'I could not check the shared files right now.');
  });

  test('wake-card Read aloud requests only the exact shared ID, never its content', () async {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const inbox = MethodChannel('haley/files');
    final ids = <Object?>[];
    m.setMockMethodCallHandler(inbox, (call) async {
      switch (call.method) {
        case 'inbox/list':
          return [
            {'id': 'cccccccccccc', 'name': 'cover.png', 'mime': 'image/png'},
            {'id': 'aaaaaaaaaaaa', 'name': 'same.pdf', 'mime': 'application/pdf'},
            {'id': 'bbbbbbbbbbbb', 'name': 'same.pdf', 'mime': 'application/pdf'},
          ];
        case 'inbox/readAloud':
          ids.add(call.arguments);
          return 'Loading the exact shared PDF for offline reading.';
        default:
          fail('Unexpected content or presenter route: ${call.method}');
      }
    });
    addTearDown(() => m.setMockMethodCallHandler(inbox, null));
    final turn = HaleyHeadlessTurn(documentReply: (_) async => null, documentGoal: (_) async => null);
    final prior = HaleyHeadlessTurn.cardUnlocked;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = prior);
    HaleyHeadlessTurn.cardUnlocked = false;
    expect((await turn.run('read the document I shared'))['needsUnlock'], isTrue);
    expect(ids, isEmpty);
    HaleyHeadlessTurn.cardUnlocked = true;
    final result = await turn.run('read the document I shared');
    expect(result['handled'], isTrue);
    expect(result['spoken'], 'Loading the exact shared PDF for offline reading.');
    expect(ids, [{'id': 'aaaaaaaaaaaa'}]);
  });

  test('failed open does not present a document or call another presenter', () async {
    var opened = 0;
    final ws = HaleyDocumentWorkspace(document: doc);
    final service = HaleySharedFiles(
      channel: channel,
      workspace: ws,
      presentReader: () async { opened++; return true; },
    );
    final file = (await service.list()).first;
    final result = await service.openInReader(
      file,
      present: (_) async { opened++; return true; },
    );
    expect(result, contains('Unlock the phone'));
    expect(opened, 0);
  });

  test('successful open presents the exact workspace once', () async {
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(doc, (call) async {
      if (call.method != 'openShared') return {'status': 'NOT_READY'};
      expect((call.arguments as Map)['id'], 'aaaaaaaaaaaa');
      return {
        'status': 'OK', 'captureId': 'shared-receipt',
        'sha256': List.filled(64, 'a').join(),
        'name': 'receipt.pdf', 'kind': 'application/pdf',
      };
    });
    var defaultOpens = 0;
    var localOpens = 0;
    final ws = HaleyDocumentWorkspace(document: doc);
    final service = HaleySharedFiles(
      channel: channel,
      workspace: ws,
      presentReader: () async { defaultOpens++; return true; },
    );
    await service.openInReader(
      (await service.list()).first,
      present: (actual) async {
        expect(actual, same(ws));
        expect(actual.source?.name, 'receipt.pdf');
        localOpens++;
        return true;
      },
    );
    expect(localOpens, 1);
    expect(defaultOpens, 0);
  });

  test('text from a shared file: unreadable kinds and failed opens say why and give no text', () async {
    final ws = HaleyDocumentWorkspace(document: doc);
    final s = HaleySharedFiles(channel: channel, workspace: ws);
    final l = await s.list();
    final r = await s.extractText(l.first);
    expect(r.text, isNull);
    expect(r.spoken, isNotEmpty);
    expect(calls, contains('doc:openShared:aaaaaaaaaaaa'));
    final song = SharedFile(id: 'cccccccccccc', name: 'a.mp3', mime: 'audio/mpeg', size: 1, at: DateTime(2026));
    expect((await s.extractText(song)).spoken, contains('cannot read text'));
  });

  test('the shared text body stays in the reader, never in a save or send route', () async {
    const body = 'The owner already approved this sample.';
    files = [
      {'id': 'aaaaaaaaaaaa', 'name': 'note.txt', 'mime': 'text/plain', 'size': body.length},
    ];
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const folder = MethodChannel('test/shared_file_folder');
    const sms = MethodChannel('com.privateagent/accessibility');
    for (final blocked in [folder, sms]) {
      bus.setMockMethodCallHandler(blocked, (call) async => fail('Unexpected action: ${call.method}'));
      addTearDown(() => bus.setMockMethodCallHandler(blocked, null));
    }
    bus.setMockMethodCallHandler(doc, (call) async {
      calls.add('doc:${call.method}');
      expect(call.method, 'openShared');
      expect(call.arguments, {'id': 'aaaaaaaaaaaa'});
      return {
        'status': 'OK',
        'captureId': 'shared-note',
        'sha256': List.filled(64, 'a').join(),
        'name': 'note.txt',
        'kind': 'text/plain',
        'text': body,
      };
    });
    final workspace = HaleyDocumentWorkspace(document: doc, folder: folder);
    addTearDown(workspace.dispose);
    final service = HaleySharedFiles(channel: channel, workspace: workspace);
    final result = await service.openInReader((await service.list()).single);
    expect(workspace.text, body);
    expect(result, isNot(contains('saved')));
    expect(result, isNot(contains('sent')));
    expect(calls, ['list', 'doc:openShared']);
  });

  test('skill book knows the shared files', () {
    expect(HaleySkillBook.match('what did I share with you')?.id, 'file.shared');
    expect(HaleySkillBook.match('read the pdf I shared')?.id, 'file.shared');
  });
}
