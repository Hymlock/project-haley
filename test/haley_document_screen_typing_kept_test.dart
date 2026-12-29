// Motorola, Dec 29: a word typed in the Text box, without "Apply text edits", then "Save edited
// text": Haley said it saved, but the file had the old text and the box went back to it. Every
// keystroke is now the workspace's draft at once, so every save, share, close, open and leave sees it.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/routine_dispatch.dart' show ConfirmationSource;

const _doc = MethodChannel('test/typing-kept-doc');
const _folder = MethodChannel('test/typing-kept-folder');

class _NoArtifacts extends HaleyArtifactStore {
  @override
  Future<List<SavedChart>> list() async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final written = <Map<Object?, Object?>>[];
  final opened = <String>[];
  setUp(() {
    written.clear();
    opened.clear();
    messenger.setMockMethodCallHandler(_doc, (call) async {
      if (call.method == 'reset') return null;
      if (call.method == 'exportFile') {
        written.add(call.arguments as Map<Object?, Object?>);
        return {'status': 'OK', 'name': 'Shed note.txt'};
      }
      opened.add(call.method);
      return {'status': 'OK', 'captureId': 'c1', 'sha256': 'a' * 64, 'kind': 'text/plain', 'name': 'Shed note.txt', 'text': 'Rake'};
    });
    messenger.setMockMethodCallHandler(_folder, (call) async {
      switch (call.method) {
        case 'currentTree':
          return {'status': 'OK', 'tree': 'content://synthetic/tree/approved', 'generation': 1};
        default:
          final args = call.arguments;
          if (args is Map && args['bytes'] is Uint8List) {
            written.add(args);
            return {'status': 'OK', 'name': 'Shed note.txt', 'uri': 'content://synthetic/doc/1'};
          }
          return {'status': 'OK', 'items': []};
      }
    });
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (call) async => null);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_doc, null);
    messenger.setMockMethodCallHandler(_folder, null);
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, null);
  });

  Future<HaleyDocumentWorkspace> opened1(WidgetTester t) async {
    final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder);
    await t.runAsync(() => ws.open(fromFolder: 'Shed note.txt'));
    expect(ws.text, 'Rake');
    opened.clear();
    return ws;
  }

  Future<void> showAndType(WidgetTester t, HaleyDocumentWorkspace ws) async {
    await t.pumpWidget(MaterialApp(home: HaleyDocumentScreen(workspace: ws, store: _NoArtifacts())));
    await t.pump();
    final box = find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Rake');
    expect(box, findsOneWidget);
    await t.enterText(box, 'Rake and hose'); // typed, "Apply text edits" never tapped
    await t.pump();
    expect(ws.text, 'Rake and hose', reason: 'the draft is the box, without Apply');
    expect(ws.unsavedWork, isTrue);
  }

  Future<void> tapButton(WidgetTester t, String label) async {
    final f = find.text(label);
    if (f.evaluate().isEmpty) await t.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f);
    await t.pump();
  }

  Future<void> saveVia(WidgetTester t, String button) async {
    final ws = await opened1(t);
    await showAndType(t, ws);
    await tapButton(t, button);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
    expect(find.text('Save copy'), findsOneWidget, reason: 'the read-back asks first');
    await t.tap(find.text('Save copy'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pumpAndSettle();
    expect(written, hasLength(1), reason: ws.status);
    expect(utf8.decode((written.single['bytes'] as Uint8List).toList(), allowMalformed: true), contains('Rake and hose'));
    expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Rake and hose'), findsOneWidget,
        reason: 'the box never goes back to the old text');
    await t.pumpWidget(const SizedBox());
  }

  testWidgets('Save edited text saves what was typed', (t) => saveVia(t, 'Save edited text'));
  testWidgets('Save as PDF saves what was typed', (t) => saveVia(t, 'Save as PDF'));

  testWidgets('End no longer offers to throw the typing away; only Discard (after a yes) does', (t) async {
    final ws = await opened1(t);
    await showAndType(t, ws);
    await t.pump();
    expect(find.text('End and discard temporary photo'), findsNothing);
    await t.scrollUntilVisible(find.text('Discard'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Discard'), findsOneWidget);
    expect(ws.source?.name, 'Shed note.txt');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the back arrow keeps what was typed, as unsaved work', (t) async {
    final ws = await opened1(t);
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(
        onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => HaleyDocumentScreen(workspace: ws, store: _NoArtifacts()))),
        child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final box = find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Rake');
    await t.enterText(box, 'Rake and hose');
    await t.pump();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(ws.text, 'Rake and hose');
    expect(ws.unsavedWork, isTrue, reason: 'the unsaved-work guard now asks before anything drops it');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('typed, then the box loses focus and the workspace notifies: the typing stays', (t) async {
    final ws = await opened1(t);
    await showAndType(t, ws);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    ws.dropChartEmailSuggestion(); // any notification
    ws.notifyListeners();
    await t.pump();
    expect(find.byWidgetPredicate((w) => w is TextField && w.controller?.text == 'Rake and hose'), findsOneWidget);
    expect(ws.text, 'Rake and hose');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('typed, then voice "save a copy" (prepareNewSave) and tapping another file see the typing', (t) async {
    final ws = await opened1(t);
    await showAndType(t, ws);
    final out = await t.runAsync(() => ws.openListed('Other.txt', 'b' * 64));
    expect(out!.spoken, contains('not saved'));
    expect(opened, isEmpty, reason: 'nothing opened over the typing');
    final ready = await t.runAsync(() => ws.prepareNewSave('txt'));
    expect(ready, isA<DocConfirm>());
    await t.runAsync(() => ws.confirm((ready as DocConfirm).token, ConfirmationSource.onScreenTap));
    expect(utf8.decode((written.single['bytes'] as Uint8List).toList()), 'Rake and hose');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a refused open is said on screen (opening another document over unsaved typing)', (t) async {
    final ws = await opened1(t);
    await showAndType(t, ws);
    await tapButton(t, 'Open image or PDF');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pumpAndSettle();
    expect(opened, isEmpty, reason: 'nothing opened over the typing');
    final said = find.textContaining('has edits that are not saved, so I kept it open');
    if (said.evaluate().isEmpty) await t.scrollUntilVisible(said, -200, scrollable: find.byType(Scrollable).first);
    expect(said, findsWidgets);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a failed Share is said on screen, never left looking like it worked', (t) async {
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    messenger.setMockMethodCallHandler(share, (call) async => throw PlatformException(code: 'no-sheet'));
    addTearDown(() => messenger.setMockMethodCallHandler(share, null));
    final ws = await opened1(t);
    await showAndType(t, ws);
    await tapButton(t, 'Share TXT');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pumpAndSettle();
    final said = find.text('Android could not open sharing.');
    if (said.evaluate().isEmpty) await t.scrollUntilVisible(said, -200, scrollable: find.byType(Scrollable).first);
    expect(said, findsWidgets);
    await t.pumpWidget(const SizedBox());
  });
}
