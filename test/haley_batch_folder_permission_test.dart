import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_permission_offer.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_permission_fixture.dart';
import 'support/haley_register_folder_fixture.dart';

Future<void> verifyWriteFolderPermission(
  HaleyBothWays h, {
  required bool wake,
  required String denial,
  bool single = false,
}) async {
  final host = RegisterPermissionFixture();
  final saved = Map.of(h.answers);
  final writes = <Object?>[];
  final plans = <String>[];
  var listings = 0;
  final request = single ? sampleRenameRequest : sampleBatchRequest;
  void seed() {
    seedFolderReview(h, writes, plans, batch: !single);
    final list = h.answers['haley/files.listTree']!;
    h.answers['haley/files.listTree'] = (args) {
      listings++;
      if (denial == 'READ_ONLY') {
        return {...(list(args) as Map), 'receiptWritable': false};
      }
      throw PlatformException(code: denial);
    };
    h.answers['haley/files.currentTree'] = (_) => {'status': denial};
  }

  host.seed(h);
  try {
    if (wake) {
      await h.card('what time is it');
      seed();
      final turn = HaleyHeadlessTurn();
      Future<Map<String, Object?>> ask(String text) => HaleyAsk(
        text,
        surface: AskSurface.card,
        source: AskSource.ownerVoice,
      ).take(() => turn.run(text));
      final refused = await ask(request);
      expect(
        refused['spoken'],
        contains(HaleyPermissionOffer.question),
        reason: h.trace.join(', '),
      );
      expect(refused['launch'], isNull);
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
      expect((await ask('yes'))['launch'], 'haley-permissions');
    } else {
      await h.screen(request, before: seed);
      expect(
        h.spoken,
        contains(HaleyPermissionOffer.question),
        reason: h.trace.join(', '),
      );
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
      expect(host.opened, isEmpty);
      await h.screen('yes', fresh: false);
      expect(host.opened, [AppPage.permissions]);
    }
    expect(listings, 1);
    expect(plans, [single ? 'file_rename' : 'file_batch']);
    expect(writes, isEmpty);
    expect(
      h.trace.where(
        (m) =>
            m.endsWith('.applyBatchStep') ||
            m.endsWith('.chooseFolder') ||
            m.endsWith('.renamePath'),
      ),
      isEmpty,
    );
  } finally {
    HaleyDocumentTools.endSession();
    h.answers
      ..clear()
      ..addAll(saved);
    host.restore();
    h.installHandlers();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final single in [false, true]) {
      for (final denial in ['FOLDER_REQUIRED', 'REVOKED', 'READ_ONLY']) {
        test(
          'folder refusal does not queue a write (wake=$wake, single=$single, $denial)',
          () async {
            final h = await HaleyBothWays.start(binding, standIn: false);
            await verifyWriteFolderPermission(
              h,
              wake: wake,
              denial: denial,
              single: single,
            );
          },
        );
      }
    }
  }
}
