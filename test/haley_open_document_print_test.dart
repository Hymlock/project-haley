import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_artifact_store.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('app and wake preview the exact active document, not the last saved file', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final workspace = HaleyDocumentWorkspace.instance;
    addTearDown(workspace.close);
    final calls = <Object?>[];
    var nativeStatus = 'OK';
    h.answers['haley/document.printOriginal'] = (args) {
      calls.add(args);
      return {'status': nativeStatus};
    };
    h.answers['haley/nearby.print'] = (_) => fail('wrong file route');
    final hash = 'a' * 64;
    void open() {
      workspace.source = const ArtifactSource(
        kind: 'pdf', name: 'Selected fixture.pdf', page: 2, pages: 4,
      );
      workspace.capture = CaptureRef('selected-page', hash);
    }
    for (final run in [h.screen, h.card]) {
      await run('print this document', before: open);
      expect(h.spoken, contains('print preview'));
      expect(h.spoken, contains('tap Print'));
      expect(h.asked, isEmpty);
      expect(calls.last, {'captureId': 'selected-page', 'sha256': hash});
      expect(h.trace, isNot(contains('haley/nearby.print')));
    }
    expect(calls, hasLength(2));
    await h.card('print the current PDF', unlocked: false, before: open);
    expect(h.spoken, contains('Unlock'));
    expect(calls, hasLength(2));

    nativeStatus = 'STALE_CAPTURE';
    await h.card('print the current PDF', before: open);
    expect(h.spoken, contains('could not verify the open document'));
    expect(calls, hasLength(3));
    expect(h.trace, isNot(contains('haley/nearby.print')));

    await workspace.close();
    for (final run in [h.screen, h.card]) {
      await run('print this document');
      expect(h.spoken, contains('Open the document you want to print'));
      expect(h.trace, isNot(contains('haley/nearby.print')));
      expect(h.asked, isEmpty);
    }
    expect(calls, hasLength(3));
  });
}
