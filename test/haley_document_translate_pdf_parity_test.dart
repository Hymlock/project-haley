import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_first_slice.dart' show answererForTest;
import 'support/haley_both_ways.dart';
import 'support/haley_register_permission_fixture.dart';

Future<void> verifyTranslatePdfRoute(
  HaleyBothWays h, {
  required bool wake,
  required String status,
}) async {
  final writable = status == 'WRITABLE';
  final w = HaleyDocumentWorkspace.instance;
  final saved = Map.of(h.answers);
  final standIn = answererForTest;
  answererForTest = null;
  final host = RegisterPermissionFixture()..seed(h);
  final writes = <Map>[];
  var translation = 0, planner = 0, picker = 0;
  h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
  h.answers['haley/models.line'] = (_) => ['m2m100'];
  h.answers['haley/translate.translate'] = (args) {
    expect(args, {'text': 'Good morning.', 'from': 'en', 'to': 'es'});
    translation++;
    return {'ok': true, 'result': 'Hola, buenos dias.'};
  };
  h.answers['haley/files.currentTree'] = (_) => writable
      ? {'status': 'OK', 'tree': 'content://fixture/tree/approved', 'generation': 7}
      : {'status': status};
  h.answers['haley/files.chooseFolder'] = (_) { picker++; return null; };
  h.answers['haley/document.exportFile'] = (args) { writes.add(Map.of(args as Map)); return {'status': 'OK'}; };
  h.answers['haley/files.createFile'] = (args) { writes.add(Map.of(args as Map)); return {'status': 'OK'}; };
  h.answers['com.local.haley/embedded_chat.beginPlanner'] = (_) { planner++; return 1; };
  Future<void> seed() async {
    await w.close();
    await w.newDocument('Fixture work', 'Good morning.');
  }
  const request = 'translate this document to Spanish and save it as a PDF';
  try {
    if (wake) { await h.card(request, before: seed); }
    else { await h.screen(request, before: seed); }
    final reply = '${h.spoken} ${h.spokenLocally}';
    expect(translation, 1, reason: '$reply ${h.trace}');
    expect(planner, 0);
    expect(writes, isEmpty);
    expect(picker, 0);
    expect(w.text, 'Hola, buenos dias.');
    expect(w.canRestoreTranslation, isTrue);
    if (!writable) {
      expect(reply, contains(HaleyPermissionOffer.question));
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
      if (wake) {
        await h.card('yes', fresh: false);
        expect(h.result['launch'], 'haley-permissions');
      } else {
        await h.screen('yes', fresh: false);
        expect(host.opened.map((p) => p.name), ['permissions']);
      }
      expect(writes, isEmpty);
    } else {
      expect(reply, allOf(contains('Fixture work (Spanish).pdf'), contains('Shall I save')));
      expect(HaleyDocumentTools.instance.hasPendingReply, isTrue);
      if (wake) {
        expect(h.result['docAck'], isA<String>());
        expect(HaleyDocumentTools.instance.acknowledge(h.result['docAck'] as String), isTrue);
        await h.card('yes', fresh: false);
      } else {
        await h.screen('yes', fresh: false);
      }
      final write = writes.single;
      expect(write['expectTree'], 'content://fixture/tree/approved');
      expect(write['expectGeneration'], 7);
      expect(write['name'].toString(), contains('Spanish'));
      expect(write['pdfFromText'] == true || write['format'] == 'pdf', isTrue);
      expect(utf8.decode(write['bytes'] as Uint8List), 'Hola, buenos dias.');
      expect(w.restoreUntranslated().spoken, isNotEmpty);
      expect(w.text, 'Good morning.');
    }
  } finally {
    HaleyDocumentTools.endSession();
    await w.close();
    host.restore();
    answererForTest = standIn;
    h.answers..clear()..addAll(saved);
    h.installHandlers();
  }
}

void main() {
  // A new or edited document left unsaved by one test is not the next test's (Dec 29 guard).
  setUp(() async {
    if (HaleyDocumentWorkspace.instance.unsavedWork) await HaleyDocumentWorkspace.instance.close(discard: true);
  });
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final status in ['FOLDER_REQUIRED', 'REVOKED', 'WRITABLE']) {
      test('Translate the open document to a reviewed PDF: wake=$wake status=$status', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await verifyTranslatePdfRoute(h, wake: wake, status: status);
      });
    }
  }
}
