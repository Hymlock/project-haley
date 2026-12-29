import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_captures.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('size of an open PDF uses the original file, not its page or an earlier share', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final workspace = HaleyDocumentWorkspace.instance;
    final capture = HaleyCaptures.instance;
    addTearDown(() async { capture.drop(); await workspace.close(); });
    final reads = <Object?>[];
    final hash = 'a' * 64;
    final at = DateTime.now().millisecondsSinceEpoch;
    h.answers['haley/files.inbox/list'] = (_) => [
      {'id': 'abc123abc123', 'name': 'Earlier.bin', 'mime': 'application/octet-stream', 'size': 4096, 'at': at},
    ];
    h.answers['haley/files.inbox/sizeOf'] = (_) => fail('The earlier inbox selection is not the PDF');
    h.answers['haley/document.originalPdfSize'] = (args) {
      reads.add(args);
      return {'status': 'OK', 'captureId': 'current-rendered-page', 'sha256': hash, 'size': 65536};
    };

    void open() {
      workspace.source = const ArtifactSource(kind: 'pdf', name: 'Open fixture.pdf', page: 2, pages: 4);
      workspace.capture = CaptureRef('current-rendered-page', hash);
    }

    Future<void> screen(String words) async { await h.screen(words, before: open); }
    Future<void> card(String words) async {
      await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
          .take(() => h.card(words, before: open, dispatchFromHome: true));
    }

    for (final on in [screen, card]) {
      await workspace.close();
      await capture.given(1);
      await on('How big is this file?');
      expect(h.spoken, 'Open fixture.pdf is 64 KB.');
      expect(h.asked, isEmpty);
      expect(reads.last, {'captureId': 'current-rendered-page', 'sha256': hash});
      expect(h.trace.where((call) => call.startsWith('haley/document.') && call != 'haley/document.originalPdfSize'), isEmpty);
    }
    expect(reads, hasLength(2));

    await h.card('How big is this file?', unlocked: false, before: open);
    expect(h.spoken, contains('Unlock'));
    expect(reads, hasLength(2));
  });

  test('a replaced PDF or a mismatched native receipt does not report a size', () async {
    const channel = MethodChannel('test/haley_open_pdf_size');
    final messenger = binding.defaultBinaryMessenger;
    final called = Completer<void>(), wait = Completer<Map<String, Object>>();
    final workspace = HaleyDocumentWorkspace(document: channel);
    final hash = 'a' * 64;
    void open(String id) {
      workspace.source = const ArtifactSource(kind: 'pdf', name: 'Original.pdf');
      workspace.capture = CaptureRef(id, hash);
    }
    open('original');
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'originalPdfSize');
      called.complete();
      return wait.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final pending = workspace.readOriginalPdfSize();
    await called.future;
    open('replacement');
    wait.complete({'status': 'OK', 'captureId': 'original', 'sha256': hash, 'size': 65536});
    expect((await pending).spoken, contains('changed or closed'));

    messenger.setMockMethodCallHandler(channel, (call) async =>
        {'status': 'OK', 'captureId': 'original', 'sha256': hash, 'size': 65536});
    expect((await workspace.readOriginalPdfSize()).spoken, 'I could not verify the size of the open PDF.');
  });
}
