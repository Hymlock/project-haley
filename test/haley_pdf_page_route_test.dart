import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_document_voice.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('Page matching accepts spoken numbers without claiming other requests', () {
    expect(matchDocumentPage('Go to page twenty-five in this PDF'), 25);
    expect(matchDocumentPage('please turn to page five!'), 5);
    expect(matchDocumentPage('do not go to page five'), isNull);
    expect(matchDocumentPage('"go to page five"'), isNull);
    expect(matchDocumentPage('go to page five and delete it'), isNull);
  });
  test('Go to page five uses the active PDF only on app and wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final workspace = HaleyDocumentWorkspace.instance;
    addTearDown(workspace.close);
    final hash = 'a' * 64;
    final nextHash = 'b' * 64;
    void open() {
      workspace.source = const ArtifactSource(kind: 'pdf', name: 'Selected fixture.pdf', page: 1, pages: 8);
      workspace.capture = CaptureRef('selected-page-two', hash);
    }
    var calls = 0;
    var responsePage = 4;
    h.answers['haley/document.page'] = (args) {
      expect(args, {'page': 4, 'captureId': 'selected-page-two', 'sha256': hash});
      calls++;
      return {'status': 'OK', 'captureId': 'selected-page-five', 'sha256': nextHash,
        'kind': 'application/pdf', 'page': responsePage, 'pages': 8, 'name': 'Selected fixture.pdf'};
    };
    for (final run in [h.screen, h.card]) {
      await run('go to page five', before: open);
      expect(h.spoken.toLowerCase(), contains('page 5 of 8'));
      expect(workspace.source?.page, 4);
      expect(h.asked, isEmpty);
    }
    expect(calls, 2);
    await h.card('go to page 5', before: open, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(calls, 2);
    await h.screen('go to page 9', before: open);
    expect(h.spoken, contains('8 pages'));
    expect(calls, 2);
    await h.screen('go to page 5');
    expect(h.spoken, contains('Open a PDF'));
    expect(calls, 2);
    responsePage = 2;
    await h.card('go to page 5', before: open);
    expect(h.spoken, isNot(contains('page 5 of 8')));
    expect(workspace.source, isNull, reason: 'invalid native response must not attach to the original source');
  });
}
