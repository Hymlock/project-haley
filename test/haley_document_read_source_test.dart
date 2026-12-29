import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_experience.dart';

import 'support/haley_both_ways.dart';

final _key = 'a' * 64;
const _words = 'A private sample line about the moon.';
const _id = 'private-local-sample';

Map<String, Object?> _page() => {
  'status': 'OK',
  'kind': 'pdf',
  'name': 'Sample.pdf',
  'captureId': _id,
  'sha256': _key,
  'page': 0,
  'pages': 1,
};
Map<String, Object?> _reading() => {
  'status': 'OK',
  'lines': [_words],
  'captureId': _id,
  'captureSha256': _key,
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/late-doc-reader');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  test(
    'private OCR returned after lock does not populate the workspace',
    () async {
      final arrived = Completer<void>();
      final release = Completer<Map<String, Object?>>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'read');
        arrived.complete();
        return release.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final w = HaleyDocumentWorkspace(document: channel);
      addTearDown(w.dispose);
      w.adopt(_page());
      var locked = false;
      final pending = runZoned(
        () => w.read(),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked},
      );
      await arrived.future.timeout(const Duration(seconds: 3));
      locked = true;
      release.complete(_reading());
      final result = await pending;
      expect(result, isA<DocFailed>());
      expect(result.spoken, contains('Unlock'));
      expect(w.text, isNull);
      expect(w.step, isNull);
      expect(w.phase, DocPhase.open);
    },
  );

  test(
    'cancel during chart verification publishes neither extracted text nor rows',
    () async {
      final arrived = Completer<void>();
      final release = Completer<Map<String, Object?>>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'read') {
          return {
            ..._reading(),
            'questions': [],
            'rows': [
              [
                {'text': 'Month', 'confidence': 1},
                {'text': 'Rain', 'confidence': 1},
              ],
              [
                {'text': 'April', 'confidence': 1},
                {'text': '5', 'confidence': 1},
              ],
            ],
          };
        }
        expect(call.method, 'current');
        arrived.complete();
        return release.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final w = HaleyDocumentWorkspace(document: channel);
      addTearDown(w.dispose);
      w.adopt(_page());
      var listening = true;
      final pending = w.read(stillActive: () => listening);
      await arrived.future.timeout(const Duration(seconds: 3));
      expect(w.text, isNull);
      expect(w.hasTable, isFalse);
      listening = false;
      release.complete({'status': 'OK', 'captureId': _id, 'sha256': _key});
      expect((await pending).spoken, contains('request ended'));
      expect(w.text, isNull);
      expect(w.step, isNull);
      expect(w.hasTable, isFalse);
      expect(w.phase, DocPhase.open);
    },
  );

  for (final wake in [false, true]) {
    for (final opened in [false, true]) {
      test(
        'local document reader has no folder prerequisite: wake=$wake open=$opened',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          await verifyDocumentReader(h, wake: wake, opened: opened);
        },
      );
    }
  }
}

Future<void> verifyDocumentReader(
  HaleyBothWays h, {
  required bool wake,
  required bool opened,
}) async {
  final handoff = <Object?>[];
  var ocr = 0;
  var folderCalls = 0;
  final w = HaleyDocumentWorkspace.instance;
  final previous = Map.of(h.answers);
  try {
    Future<void> seed() async {
      await w.close();
      if (opened) w.adopt(_page());
      for (final action in [
        'listSelectedFolder',
        'listTree',
        'currentTree',
        'chooseFolder',
      ]) {
        h.answers['haley/files.$action'] = (_) {
          folderCalls++;
          throw PlatformException(code: 'FOLDER_REQUIRED');
        };
      }
      h.answers['haley/document.read'] = (args) {
        expect(args, {'captureId': _id, 'sha256': _key});
        ocr++;
        return _reading();
      };
      h.answers['haley/reader.beginTextRead'] = (_) => 73;
      h.answers['haley/reader.cancelTextRead'] = (_) => true;
      h.answers['haley/reader.releaseTextRead'] = (_) => true;
      h.answers['haley/reader.readText'] = (args) {
        handoff.add(args);
        return 'Reading the document.';
      };
    }

    const request = 'read this document';
    if (wake) {
      await h.card(request, before: seed);
    } else {
      await h.screen(request, before: seed);
    }

    expect(folderCalls, 0);
    expect(ocr, opened ? 1 : 0);
    expect(
      h.trace.where(
        (call) =>
            call.contains('embedded_chat.plan') ||
            call.endsWith('.readScreenPage') ||
            call.endsWith('.fetch'),
      ),
      isEmpty,
    );
    if (opened) {
      expect(handoff, [containsPair('text', _words)]);
      expect(h.spoken, contains('Reading the document'));
      expect(h.spoken, isNot(contains(_words)));
    } else {
      expect(handoff, isEmpty);
      expect(h.spoken, contains('Open a document first'));
    }
  } finally {
    await w.close();
    h.answers
      ..clear()
      ..addAll(previous);
    h.installHandlers();
  }
}
