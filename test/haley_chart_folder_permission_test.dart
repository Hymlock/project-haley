import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_permission_offer.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_permission_fixture.dart';
import 'support/haley_register_receipt_fixture.dart';

const chartSave = 'save this chart as a picture';

Future<void> verifyChartFolderPermission(HaleyBothWays h, {required bool wake, String folderStatus = 'FOLDER_REQUIRED'}) async {
  final host = RegisterPermissionFixture();
  final fixture = RegisterReceiptFixture();
  final saved = Map.of(h.answers);
  var plans = 0;
  var folderChecks = 0;
  Future<void> seed() async {
    await fixture.seed(h);
    expect(await HaleyDocumentWorkspace.instance.read(), isA<DocDone>());
    const native = 'com.local.haley/embedded_chat';
    h.answers['$native.plan'] = (_) {
      plans++;
      return {
        'reply': '{"action":"doc_save","params":{"format":"png"},"is_complete":false}',
        'timing': {},
      };
    };
    h.answers['haley/files.currentTree'] = (_) {
      folderChecks++;
      return {'status': folderStatus};
    };
    h.answers['haley/document.exportFile'] = (_) => throw StateError('Missing-grant chart was exported');
  }
  host.seed(h);
  try {
    if (wake) {
      await h.card('what time is it');
      await seed();
      final turn = HaleyHeadlessTurn();
      Future<Map<String, Object?>> card(String text) => HaleyAsk(text,
          surface: AskSurface.card, source: AskSource.ownerVoice).take(() => turn.run(text));
      final refused = await card(chartSave);
      expect(refused['spoken'], contains(HaleyPermissionOffer.question), reason: h.trace.join(', '));
      expect(refused['launch'], isNull);
      expect(host.opened, isEmpty);
      final accepted = await card('yes');
      expect(accepted['launch'], 'haley-permissions');
    } else {
      await h.screen(chartSave, before: seed);
      expect(h.spoken, contains(HaleyPermissionOffer.question), reason: h.trace.join(', '));
      expect(host.opened, isEmpty);
      await h.screen('yes', fresh: false);
      expect(host.opened, [AppPage.permissions]);
    }
    expect(plans, 1, reason: 'do not retry a blocked chart export with the planner');
    expect(folderChecks, 1);
    expect(h.trace.where((m) => m == 'haley/document.exportFile' ||
        m.endsWith('.chooseFolder')), isEmpty);
  } finally {
    await HaleyDocumentWorkspace.instance.close();
    h.answers..clear()..addAll(saved);
    host.restore();
    h.installHandlers();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final status in ['FOLDER_REQUIRED', 'REVOKED', 'NO_WRITE_SCOPE']) {
      test('approved chart folder $status goes only to Permissions (wake=$wake)', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await verifyChartFolderPermission(h, wake: wake, folderStatus: status);
      });
    }
  }
}
