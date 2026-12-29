import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_first_slice.dart' show answererForTest;
import 'package:private_agent/services/haley_permission_offer.dart';
import 'support/haley_both_ways.dart';
import 'support/haley_register_folder_fixture.dart';
import 'support/haley_register_permission_fixture.dart';

Future<void> verifyFileDeleteReview(HaleyBothWays h, {
  required bool wake,
  required String state,
}) async {
  final saved = Map.of(h.answers);
  final standIn = answererForTest;
  answererForTest = null;
  final host = RegisterPermissionFixture()..seed(h);
  final writes = <Object?>[];
  final plan = <String>[];
  final verifiedKey = List.filled(64, 'a').join();
  var obsoleteEntriesAttempted = 0;
  Future<void> seed() async {
    seedFolderReview(h, writes, plan, delete: true);
    h.answers['haley/files.listTree'] = (_) {
      if (const {'REVOKED', 'FOLDER_REQUIRED'}.contains(state)) {
        throw PlatformException(code: state);
      }
      return {
        'items': [
          {'path': 'Old Draft.txt', 'directory': false, 'size': 12,
           if (state != 'MISSING_KEY') 'writeKey': verifiedKey},
        ],
        'receiptTree': 'synthetic tree',
        'receiptGeneration': 1,
        'receiptWritable': state != 'READ_ONLY',
      };
    };
    h.answers['haley/files.deletePath'] = (_) {
      obsoleteEntriesAttempted++;
      return {'status': 'FAILED'};
    };
    h.answers['haley/files.applyBatchStep'] = (args) {
      writes.add(args);
      return {'status': state == 'STALE' ? 'STALE_SELECTION' : 'OK'};
    };
  }

  try {
    if (wake) { await h.card(sampleDeleteRequest, before: seed); }
    else { await h.screen(sampleDeleteRequest, before: seed); }
    final reply = '${h.spoken} ${h.spokenLocally}';
    expect(writes, isEmpty);
    expect(obsoleteEntriesAttempted, 0);
    if (const {'REVOKED', 'FOLDER_REQUIRED', 'READ_ONLY'}.contains(state)) {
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
    } else if (state == 'MISSING_KEY') {
      expect(reply, contains('could not verify'));
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
      expect(writes, isEmpty);
    } else {
      expect(reply, allOf(contains('Old Draft.txt'), contains('cannot be undone')));
      expect(HaleyDocumentTools.instance.hasPendingReply, isTrue);
      if (wake) {
        expect(h.result['docAck'], isA<String>());
        expect(HaleyDocumentTools.instance.acknowledge(h.result['docAck'] as String), isTrue);
        await h.card('yes', fresh: false);
      } else {
        await h.screen('yes', fresh: false);
      }
      expect(obsoleteEntriesAttempted, 0);
      expect(writes, [allOf(
        containsPair('op', 'deletePath'),
        containsPair('path', 'Old Draft.txt'),
        containsPair('sourceKey', verifiedKey),
        containsPair('expectTree', 'synthetic tree'),
        containsPair('expectGeneration', 1),
      )]);
      if (state == 'STALE') {
        expect('${h.spoken} ${h.spokenLocally}', contains('changed'));
      }
    }
  } finally {
    HaleyDocumentTools.endSession();
    host.restore();
    answererForTest = standIn;
    h.answers..clear()..addAll(saved);
    h.installHandlers();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final state in ['FOLDER_REQUIRED', 'REVOKED', 'READ_ONLY', 'MISSING_KEY', 'STALE', 'OK']) {
      test('Reviewed single-file operation: wake=$wake state=$state', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await verifyFileDeleteReview(h, wake: wake, state: state);
      });
    }
  }
}
