// Motorola, Dec 29: edit a .txt on the document screen, Apply, leave with the back arrow and
// come back: the text box was empty while the workspace still held the edit, and Apply then
// wrote the empty box over it. The box now starts from what the workspace holds.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_workspace.dart';

const _doc = MethodChannel('test/text-return-doc');
const _folder = MethodChannel('test/text-return-folder');

class _NoArtifacts extends HaleyArtifactStore {
  @override
  Future<List<SavedChart>> list() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    messenger.setMockMethodCallHandler(_doc, (call) async => call.method == 'reset' ? null
        : {'status': 'OK', 'captureId': 'c1', 'sha256': 'a' * 64, 'kind': 'text/plain', 'name': 'Shed note.txt', 'text': 'Rake'});
    messenger.setMockMethodCallHandler(_folder, (call) async => switch (call.method) {
          'currentTree' => {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1},
          _ => {'status': 'OK', 'items': []},
        });
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (call) async => null);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, null);
  });

  testWidgets('leave and come back: the box shows the held edit, and Apply keeps it', (tester) async {
    final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder);
    await tester.runAsync(() => ws.open(fromFolder: 'Shed note.txt'));
    expect(ws.editText('Rake and hose', owner: true), isA<DocDone>());
    Widget screen() => MaterialApp(home: HaleyDocumentScreen(workspace: ws, store: _NoArtifacts()));
    // Come back: a new screen over the same workspace.
    await tester.pumpWidget(screen());
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(screen());
    await tester.pump();
    final box = tester.widgetList<TextField>(find.byType(TextField)).firstWhere((f) => f.controller?.text.isNotEmpty == true,
        orElse: () => throw TestFailure('no text box holds the edit'));
    expect(box.controller!.text, 'Rake and hose');
    final apply = find.text('Apply text edits');
    await tester.scrollUntilVisible(apply, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(apply);
    await tester.pump();
    expect(ws.text, 'Rake and hose', reason: 'Apply wrote back what the box holds: the edit');
    expect(ws.unsavedWork, isTrue, reason: 'Save still has the edit to save');
    await tester.pumpWidget(const SizedBox());
  });
}
