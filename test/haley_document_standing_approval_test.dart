import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_document_fixtures.dart';
import 'support/haley_register_folder_fixture.dart';

Future<void> allowInFixture(String id) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setStringList('haley_always_allow_v1', [id]);
  await HaleyApprovals.instance.refresh();
  expect(HaleyApprovals.instance.isAlways(id), isTrue);
  addTearDown(() async {
    await prefs.remove('haley_always_allow_v1');
    await HaleyApprovals.instance.refresh();
    HaleyDocumentTools.endSession();
  });
}

void main() {
  // A new or edited document left unsaved by one test is not the next test's (Dec 29 guard).
  setUp(() async {
    if (HaleyDocumentWorkspace.instance.unsavedWork) await HaleyDocumentWorkspace.instance.close(discard: true);
  });
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('a locked wake cannot spend either standing grant', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    await allowInFixture('files.delete');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('haley_always_allow_v1', ['files.delete', 'files.save']);
    await HaleyApprovals.instance.refresh();
    final writes = <Object?>[];
    for (final words in [
      sampleDeleteRequest,
      shortPlant,
      'translate this document to Spanish and save it as a PDF',
    ]) {
      await h.card(words, unlocked: false, before: () async {
        seedFolderReview(h, writes, [], delete: true);
        seedPlantDraft(h, steps: [], writes: writes);
        writes.clear();
        h.answers['haley/document.exportFile'] = (args) {
          writes.add(args);
          return {'status': 'OK'};
        };
        await HaleyDocumentWorkspace.instance.newDocument('Fixture work', 'Good morning.');
      });
      expect(writes, isEmpty, reason: '${h.spoken} ${h.trace}');
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
    }
  });
  for (final wake in [false, true]) {
    final side = wake ? 'wake' : 'app';
    Future<void> run(HaleyBothWays h, String words, {Future<void> Function()? before}) async {
      if (wake) {
        await h.card(words, before: before);
      } else {
        await h.screen(words, before: before);
      }
    }

    for (final state in ['OK', 'STALE_SELECTION', 'REVOKED']) {
      test('$side standing delete submits exactly the checked receipt: $state', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await allowInFixture('files.delete');
        final attempted = <Object?>[];
        final plan = <String>[];
        seedFolderReview(h, attempted, plan, delete: true);
        var deletes = 0;
        h.answers['haley/files.applyBatchStep'] = (args) {
          attempted.add(args);
          if (state == 'OK') deletes++;
          return {'status': state};
        };
        await run(h, sampleDeleteRequest);
        expect(attempted.single, allOf(
          containsPair('op', 'deletePath'),
          containsPair('path', 'Old Draft.txt'),
          containsPair('sourceKey', 'e' * 64),
          containsPair('expectTree', 'synthetic tree'),
          containsPair('expectGeneration', 1),
        ), reason: '${h.spoken} ${h.trace}');
        expect(deletes, state == 'OK' ? 1 : 0);
        expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
        expect('${h.spoken} ${h.spokenLocally}'.toLowerCase(),
            state == 'OK' ? contains('deleted') : isNot(contains('i deleted')));
      });
    }

    for (final pdf in [false, true]) {
      test('$side standing new save writes once into the reviewed folder: PDF=$pdf', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await allowInFixture('files.save');
        final writes = <Object?>[];
        final ws = HaleyDocumentWorkspace.instance;
        const destination = 'content://fixture/tree/approved';
        Future<void> seed() async {
          seedPlantDraft(h, steps: [], writes: writes);
          h.answers['haley/files.currentTree'] = (_) =>
              {'status': 'OK', 'tree': destination, 'generation': 7};
          h.answers['haley/document.exportFile'] = (args) {
            writes.add(args);
            return {'status': 'OK'};
          };
          if (!pdf) return;
          await ws.newDocument('Fixture work', 'Good morning.');
          h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
          h.answers['haley/models.line'] = (_) => ['m2m100'];
          h.answers['haley/translate.translate'] = (_) =>
              {'ok': true, 'result': 'Hola, buenos dias.'};
        }

        await run(h, pdf ? 'translate this document to Spanish and save it as a PDF' : shortPlant,
            before: seed);
        expect(writes, hasLength(1), reason: '${h.spoken} ${h.trace}');
        expect(writes.single, allOf(containsPair('expectTree', destination),
            containsPair('expectGeneration', 7),
            containsPair('name', pdf ? 'Fixture work (Spanish).pdf' : 'Houseplant Care.docx')));
        expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
        expect('${h.spoken} ${h.spokenLocally}', isNot(contains('Shall I save')));
      });
    }
  }
}
