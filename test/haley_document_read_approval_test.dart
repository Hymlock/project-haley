import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_permission_offer.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_permission_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final empty in [false, true]) {
      test(
        'listing a readable approved folder needs no write grant: $wake, $empty',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          var reads = 0;
          void seed() {
            h.answers['haley/files.listSelectedFolder'] = (_) {
              reads++;
              return {
                'receiptWritable': false,
                'items': [
                  if (!empty)
                    {'name': 'Private sample.pdf', 'directory': false},
                ],
                'more': false,
              };
            };
          }

          const request = 'list documents in my approved folder';
          if (wake) {
            await h.card(request, before: seed);
          } else {
            await h.screen(request, before: seed);
          }
          final spoken = '${h.spoken} ${h.spokenLocally}';
          expect(reads, 1);
          expect(
            spoken,
            contains(empty ? 'There are no documents' : 'Private sample.pdf'),
          );
          expect(spoken, isNot(contains(HaleyPermissionOffer.question)));
        },
      );
    }
  }
  for (final wake in [false, true]) {
    for (final request in [
      'list documents in my approved folder',
      'open the budget spreadsheet',
    ]) {
      for (final status in [
        'FOLDER_REQUIRED',
        'REVOKED',
        'LOCKED',
        'NOT_AVAILABLE',
      ]) {
        test(
          'document read keeps the true folder denial: $wake, $request, $status',
          () async {
            final h = await HaleyBothWays.start(binding, standIn: false);
            await verifyDocumentReadApproval(
              h,
              wake: wake,
              request: request,
              status: status,
            );
          },
        );
      }
    }
  }
}

Future<void> verifyDocumentReadApproval(
  HaleyBothWays h, {
  required bool wake,
  required String request,
  required String status,
}) async {
  final recorded = <String>[];
  final host = RegisterPermissionFixture();
  final answers = Map.of(h.answers);
  host.seed(h);
  try {
    var planned = 0;
    void seed() {
      const planner = 'com.local.haley/embedded_chat';
      h.answers['$planner.beginPlanner'] = (_) => 1;
      h.answers['$planner.endPlanner'] = (_) => null;
      h.answers['$planner.plan'] = (_) {
        planned++;
        return {
          'reply':
              '{"action":"doc_open","params":{"name":"Budget","type":"spreadsheet"}}',
          'timing': {},
        };
      };
      h.answers['haley/files.listSelectedFolder'] = (_) {
        recorded.add('approved list');
        throw PlatformException(code: status);
      };
      h.answers['haley/files.listTree'] = (_) {
        recorded.add('approved list');
        throw PlatformException(code: status);
      };
      h.answers['haley/document.openFromFolder'] = (_) {
        recorded.add('opened an unreviewed file');
        return {'status': 'NOT_DOCUMENT'};
      };
      h.answers['haley/office.open'] = (_) {
        recorded.add('opened an unreviewed workbook');
        return {'status': 'NOT_DOCUMENT'};
      };
    }

    if (wake) {
      await h.card(request, before: seed);
    } else {
      await h.screen(request, before: seed);
    }
    final spoken = '${h.spoken} ${h.spokenLocally}'.toLowerCase();
    final evidence = '${h.trace.join(', ')} -> $spoken';
    expect(recorded, ['approved list'], reason: evidence);
    if (status == 'FOLDER_REQUIRED' || status == 'REVOKED') {
      expect(
        spoken,
        contains(HaleyPermissionOffer.question.toLowerCase()),
        reason: evidence,
      );
      expect(host.opened, isEmpty);
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
      if (wake) {
        expect(h.result['launch'], isNull);
        await h.card('yes', fresh: false);
        expect(h.result['launch'], 'haley-permissions');
      } else {
        await h.screen('yes', fresh: false);
        expect(host.opened, [AppPage.permissions]);
      }
      expect(recorded, ['approved list']);
    } else if (status == 'LOCKED') {
      expect(spoken, contains('unlock'), reason: evidence);
      expect(
        spoken,
        isNot(contains(HaleyPermissionOffer.question.toLowerCase())),
        reason: evidence,
      );
    } else {
      expect(spoken, contains('folder'), reason: evidence);
      expect(
        spoken,
        isNot(contains(HaleyPermissionOffer.question.toLowerCase())),
        reason: evidence,
      );
    }
    expect(planned, !wake && request.startsWith('open') ? 1 : 0);
  } finally {
    HaleyDocumentTools.endSession();
    host.restore();
    h.answers
      ..clear()
      ..addAll(answers);
    h.installHandlers();
  }
}
