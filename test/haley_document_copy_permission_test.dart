import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_permission_offer.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_document_fixtures.dart';
import 'support/haley_register_permission_fixture.dart';

const _edit = 'replace Monday with Tuesday in this document';
const _save = 'save this document as a text file';

Future<void> verifyEditedDocumentCopyPermission(HaleyBothWays h,
    {required bool wake}) async {
  final host = RegisterPermissionFixture();
  final baseline = Map.of(h.answers);
  final steps = <String>[];
  final ws = HaleyDocumentWorkspace.instance;
  var grants = 0, saves = 0;
  Future<void> seed() async {
    await seedTextEdit(h, steps);
    h.answers['haley/files.currentTree'] = (_) {
      grants++;
      return {'status': 'FOLDER_REQUIRED'};
    };
    for (final method in ['haley/document.exportFile', 'haley/files.createFile']) {
      h.answers[method] = (_) {
        saves++;
        throw StateError('A denied document was written');
      };
    }
  }
  void saveStep() {
    h.answers['com.local.haley/embedded_chat.plan'] = (_) {
      steps.add('doc_save');
      return {'reply': '{"action":"doc_save","params":{"format":"txt"}}', 'timing': {}};
    };
  }
  host.seed(h);
  try {
    if (wake) {
      await h.card('what time is it');
      await seed();
      final turn = HaleyHeadlessTurn();
      Future<Map<String, Object?>> ask(String text) => HaleyAsk(text,
          surface: AskSurface.card, source: AskSource.ownerVoice).take(() => turn.run(text));
      await ask(_edit);
      expect(ws.text, 'The appointment is Tuesday.');
      expect(grants, 0, reason: 'reviewing the text requires no writable folder');
      saveStep();
      final denied = await ask(_save);
      expect(denied['spoken'], contains(HaleyPermissionOffer.question), reason: h.trace.join(', '));
      expect(denied['launch'], isNull);
      expect((await ask('yes'))['launch'], 'haley-permissions');
    } else {
      await h.screen(_edit, before: seed);
      expect(ws.text, 'The appointment is Tuesday.');
      expect(grants, 0, reason: 'reviewing the text requires no writable folder');
      saveStep();
      await h.screen(_save, fresh: false);
      expect(h.spoken, contains(HaleyPermissionOffer.question), reason: h.trace.join(', '));
      expect(host.opened, isEmpty);
      await h.screen('yes', fresh: false);
      expect(host.opened, [AppPage.permissions]);
    }
    expect(steps.where((step) => step == 'doc_edit_text'), hasLength(1));
    expect(steps.where((step) => step == 'doc_save').length, lessThanOrEqualTo(1));
    expect(grants, 1);
    expect(saves, 0);
    expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
    expect(ws.text, 'The appointment is Tuesday.');
  } finally {
    await ws.close();
    h.answers..clear()..addAll(baseline);
    host.restore();
    h.installHandlers();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test('editing works without a write grant; Save only offers Permissions (wake=$wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      await verifyEditedDocumentCopyPermission(h, wake: wake);
    });
  }
}
