// Goal 1 reviewed email draft: voice and screen share reviewDraft, which
// only asks Android's review dialog to appear.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

const _doc = MethodChannel('test/document-draft');
const _folder = MethodChannel('test/folder-draft');
final _sha = List.filled(64, 'a').join();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final drafts = <Map>[];
  late Future<Object?> Function() reply;

  setUp(() {
    drafts.clear();
    reply = () async => {'status': 'EMAIL_PICKER_OPENED', 'spoken': 'Choose your email app.'};
    messenger.setMockMethodCallHandler(_folder, (call) async => {'status': 'OK'});
    messenger.setMockMethodCallHandler(_doc, (call) async {
      switch (call.method) {
        case 'openFromFolder':
          final name = (call.arguments as Map)['name'] as String;
          return {
            'status': 'OK',
            'kind': name.endsWith('.txt') ? 'text/plain' : 'image/jpeg',
            'name': name,
            'captureId': 'cap-$name',
            'sha256': _sha,
          };
        case 'reviewOriginal':
          drafts.add(call.arguments as Map);
          return reply();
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

  group('voice match', () {
    test('only an explicit draft of the open document', () {
      expect(
        matchDocumentEmailDraft('Email this document to ann at example dot com.'),
        'ann at example dot com',
      );
      expect(
        matchDocumentEmailDraft('draft an email with the photo to Ann'),
        'Ann',
      );
      expect(matchDocumentEmailDraft('email Ann'), isNull);
      expect(matchDocumentEmailDraft('send this document to ann@example.com'), isNull);
    });

    test('recipient must be one literal address', () {
      expect(
        HaleyDocumentWorkspace.normalizeDraftRecipient('Ann at Example dot com'),
        'ann@example.com',
      );
      expect(HaleyDocumentWorkspace.normalizeDraftRecipient('Ann'), isNull);
      expect(
        HaleyDocumentWorkspace.normalizeDraftRecipient('a@x.com, b@y.com'),
        isNull,
      );
      expect(HaleyDocumentWorkspace.normalizeDraftRecipient('Mom'), isNull);
    });
  });

  test('exact recipient and attachment go to the native review', () async {
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    final out = await w.reviewDraft('ann at example dot com');
    expect(out, isA<DocHandoff>());
    expect((out as DocHandoff).kind, 'email');
    expect(drafts.single, {
      'captureId': 'cap-Receipt.jpg',
      'sha256': _sha,
      'recipient': 'ann@example.com',
    });
  });

  test('a name is asked back, never guessed or looked up', () async {
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    final out = await w.reviewDraft('Mom');
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('full email address'));
    expect(drafts, isEmpty);
  });

  test('denied consent in the review dialog opens no draft', () async {
    reply = () async => {'status': 'CANCELLED', 'spoken': 'No draft was opened.'};
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    final out = await w.reviewDraft('ann@example.com');
    expect(out, isA<DocFailed>());
    expect(out.spoken, 'No draft was opened.');
  });

  test('a replaced document does not conceal a picker Android already opened', () async {
    final gate = Completer<Object?>();
    reply = () => gate.future;
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    final pending = w.reviewDraft('ann@example.com');
    await pumpEventQueue();
    await w.close();
    gate.complete({'status': 'EMAIL_PICKER_OPENED'});
    final out = await pending;
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('document changed'));
    expect(out.spoken, contains('already opened'));
    expect(out.spoken, isNot(contains('no draft was opened')));
    expect(drafts, hasLength(1));
  });

  test('a late share sheet names the original attachment without reporting a send', () async {
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    var active = true;
    reply = () async {
      active = false;
      return {'status': 'SHARE_SHEET_OPENED'};
    };
    final out = await w.reviewDraft('ann@example.com', stillActive: () => active);
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('already opened'));
    expect(out.spoken, contains('original document photo'));
    expect(drafts, hasLength(1));
  });

  test('a replaced voice turn never reaches the native review', () async {
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    final out = await w.reviewDraft('ann@example.com', stillActive: () => false);
    expect(out, isA<DocFailed>());
    expect(drafts, isEmpty);
  });

  test('stale native capture is reported, not retried', () async {
    reply = () async => {'status': 'STALE_CAPTURE'};
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    final out = await w.reviewDraft('ann@example.com');
    expect(out.spoken, contains('document changed'));
    expect(drafts, hasLength(1));
  });

  test('takeover blocks the voice draft but not the owner screen', () async {
    final w = make();
    await w.open(fromFolder: 'Receipt.jpg');
    w.takeOver();
    expect(await w.reviewDraft('ann@example.com'), isA<DocFailed>());
    expect(drafts, isEmpty);
    expect(
      await w.reviewDraft('ann@example.com', owner: true),
      isA<DocHandoff>(),
    );
  });

  test('text files and no document never draft', () async {
    final w = make();
    expect(await w.reviewDraft('ann@example.com'), isA<DocFailed>());
    await w.open(fromFolder: 'Notes.txt');
    expect(await w.reviewDraft('ann@example.com'), isA<DocFailed>());
    expect(drafts, isEmpty);
  });
}
