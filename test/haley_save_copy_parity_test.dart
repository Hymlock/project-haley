import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'support/haley_both_ways.dart';
import 'support/haley_register_permission_fixture.dart';

Future<void> verifySaveCopyRoute(
  HaleyBothWays h, {
  required bool wake,
  required String state,
}) async {
  final w = HaleyDocumentWorkspace.instance;
  final host = RegisterPermissionFixture();
  final saved = Map.of(h.answers);
  host.seed(h);
  var effects = 0, checks = 0, planners = 0;
  final writes = <Object?>[];
  Future<void> seed() async {
    await w.close();
    if (state != 'EMPTY') await w.newDocument('Fixture work', 'A garden note.');
    h.answers['haley/files.currentTree'] = (_) {
      checks++;
      return state == 'WRITABLE'
          ? {
              'status': 'OK',
              'tree': 'content://fixture/tree/approved',
              'generation': 7,
            }
          : {'status': state};
    };
    for (final key in [
      'haley/files.createFile',
      'haley/files.chooseFolder',
      'haley/document.exportFile',
    ]) {
      h.answers[key] = (args) {
        effects++;
        if (key == 'haley/files.createFile') writes.add(args);
        return {'status': 'OK'};
      };
    }
    h.answers['com.local.haley/embedded_chat.beginPlanner'] = (_) {
      planners++;
      return 1;
    };
    h.answers['com.local.haley/embedded_chat.endPlanner'] = (_) => null;
    h.answers['com.local.haley/embedded_chat.plan'] = (_) => {
      'reply': '{"action":"doc_save","params":{"format":"docx"}}',
      'timing': {},
    };
  }

  try {
    if (wake) {
      await h.card('save a copy', before: seed);
    } else {
      await h.screen('save a copy', before: seed);
    }
    final reply = '${h.spoken} ${h.spokenLocally}';
    expect(effects, 0);
    expect(planners, 0);
    if (state == 'EMPTY') {
      expect(checks, 0);
      expect(reply, contains('Open a document first'));
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
    } else if (state == 'WRITABLE') {
      expect(checks, 1);
      expect(
        reply,
        allOf(contains('Fixture work.docx'), contains('Shall I save')),
      );
      expect(HaleyDocumentTools.instance.hasPendingReply, isTrue);
      if (wake) {
        final ack = h.result['docAck'];
        expect(ack, isA<String>());
        expect(HaleyDocumentTools.instance.acknowledge(ack as String), isTrue);
        await h.card('yes', fresh: false);
      } else {
        await h.screen('yes', fresh: false);
      }
      expect(effects, 1);
      expect(writes, [
        allOf(
          containsPair('name', 'Fixture work.docx'),
          containsPair('expectTree', 'content://fixture/tree/approved'),
          containsPair('expectGeneration', 7),
        ),
      ]);
    } else {
      expect(checks, 1);
      expect(
        reply,
        contains(HaleyPermissionOffer.question),
        reason: h.trace.join(', '),
      );
      expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
      expect(host.opened, isEmpty);
      if (wake) {
        await h.card('yes', fresh: false);
        expect(h.result['launch'], 'haley-permissions');
      } else {
        await h.screen('yes', fresh: false);
        expect(host.opened.map((p) => p.name), ['permissions']);
      }
      expect(effects, 0);
    }
  } finally {
    HaleyDocumentTools.endSession();
    await w.close();
    host.restore();
    h.answers
      ..clear()
      ..addAll(saved);
    h.installHandlers();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final state in ['EMPTY', 'REVOKED', 'FOLDER_REQUIRED', 'WRITABLE']) {
      test('Save a Copy route: wake=$wake, state=$state', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        await verifySaveCopyRoute(h, wake: wake, state: state);
      });
    }
  }
}
