import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_first_slice.dart' show answererForTest;
import 'package:private_agent/services/haley_permission_offer.dart';
import 'support/haley_both_ways.dart';
import 'support/haley_register_document_fixtures.dart';
import 'support/haley_register_permission_fixture.dart';

Future<void> verifyDraftFolderOffer(HaleyBothWays h, {
  required bool wake,
  required String status,
}) async {
  final previous = Map.of(h.answers);
  final standIn = answererForTest;
  answererForTest = null;
  final host = RegisterPermissionFixture()..seed(h);
  final ws = HaleyDocumentWorkspace.instance;
  final steps = <String>[];
  final writes = <Object?>[];
  var checks = 0;
  Future<void> seed() async {
    await ws.close();
    seedPlantDraft(h, steps: steps, writes: writes);
    h.answers['haley/files.currentTree'] = (_) {
      checks++;
      return {'status': status};
    };
  }
  try {
    if (wake) { await h.card(shortPlant, before: seed); }
    else { await h.screen(shortPlant, before: seed); }
    final body = ws.text;
    final reply = '${h.spoken} ${h.spokenLocally}';
    expect(body, contains('Water only when'));
    expect(checks, 1);
    expect(steps, ['doc_write'], reason: 'write once and stop for the owner');
    expect(writes, isEmpty);
    expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
    expect(reply, contains(HaleyPermissionOffer.question));
    expect(host.opened, isEmpty);
    if (wake) {
      await h.card('yes', fresh: false);
      expect(h.result['launch'], 'haley-permissions');
    } else {
      await h.screen('yes', fresh: false);
      expect(host.opened.map((p) => p.name), ['permissions']);
    }
    expect(writes, isEmpty);
    expect(ws.text, body);
  } finally {
    HaleyDocumentTools.endSession();
    await ws.close();
    host.restore();
    answererForTest = standIn;
    h.answers..clear()..addAll(previous);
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
    for (final status in ['FOLDER_REQUIRED', 'REVOKED']) {
      test('A new draft remains intact without folder access: wake=$wake status=$status', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await verifyDraftFolderOffer(h, wake: wake, status: status);
      });
    }
  }
}
