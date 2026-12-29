import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

import 'support/haley_both_ways.dart';
import 'support/haley_register_folder_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('bulk controls stay scoped to file and folder nouns', () {
    final tools = HaleyDocumentTools(HaleyDocumentWorkspace());
    expect(tools.wants(sampleBatchRequest), isTrue);
    expect(tools.wants('delete all my messages'), isFalse);
    expect(tools.wants('move every appointment'), isFalse);
  });

  for (final card in [false, true]) {
    test(
      '${card ? 'wake card' : 'screen'} stages but does not delete the old draft',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final writes = <Object?>[];
        final plan = <String>[];
        final go = card ? h.card : h.screen;
        await go(
          sampleDeleteRequest,
          before: () => seedFolderReview(h, writes, plan, delete: true),
        );
        verifyFolderReview(
          h,
          writes,
          plan,
          card ? 'wake card' : 'screen',
          delete: true,
        );
      },
    );
    for (final batch in [false, true]) {
      test(
        '${card ? 'wake card' : 'screen'} stages the exact ${batch ? 'batch' : 'single'} rename',
        () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          final writes = <Object?>[];
          final plan = <String>[];
          final go = card ? h.card : h.screen;
          await go(
            batch ? sampleBatchRequest : sampleRenameRequest,
            before: () => seedFolderReview(h, writes, plan, batch: batch),
          );
          verifyFolderReview(
            h,
            writes,
            plan,
            card ? 'wake card' : 'screen',
            batch: batch,
          );
        },
      );
    }
  }
}
