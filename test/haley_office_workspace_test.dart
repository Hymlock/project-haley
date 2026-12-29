// Goal 1 (Office) regressions for the shared voice/manual Office session.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/routine_dispatch.dart'
    show ConfirmationSource;

const _doc = MethodChannel('test/document');
const _folder = MethodChannel('test/folder');
const _office = MethodChannel('test/office');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final office = <MethodCall>[];
  late StreamController<Object?> events;
  late Map<String, Object?> Function(String name) openReply;
  late String? grantTree;
  late int grantGeneration;
  late int copyWrites;
  var openedSession = 0;
  var openedName = '';

  HaleyDocumentWorkspace make() => HaleyDocumentWorkspace(
    document: _doc,
    folder: _folder,
    office: _office,
    officeEvents: events.stream,
  );

  late String? freeName;

  setUp(() async {
    office.clear();
    freeName = null;
    openedSession = 0;
    grantTree = 'content://fixture/tree/office';
    grantGeneration = 8;
    copyWrites = 0;
    events = StreamController<Object?>.broadcast();
    openReply = (name) => {'status': 'OK', 'name': name, 'kind': 'xlsx'};
    messenger.setMockMethodCallHandler(_office, (call) async {
      // The snapshot read after an open is bookkeeping, not a command; it is not counted.
      if (call.method == 'session') {
        if (openedSession == 0) return {'status': 'NOT_OPEN'};
        return {'status': 'OK', 'sessionId': openedSession, 'name': openedName, 'modified': false, 'ownerHold': false};
      }
      office.add(call);
      if (call.method == 'open') {
        final r = {'sessionId': 1, ...openReply((call.arguments as Map)['name'] as String)};
        if (r['status'] == 'OK') {
          openedSession = r['sessionId'] as int;
          openedName = '${r['name']}';
        }
        return r;
      }
      if (call.method == 'freeName') return freeName == null ? {'status': 'OK'} : {'status': 'OK', 'name': freeName};
      if (call.method == 'saveCopy') {
        final args = call.arguments as Map;
        if (args['expectTree'] != null &&
            (args['expectTree'] != grantTree || args['expectGeneration'] != grantGeneration)) {
          return {'status': 'FOLDER_CHANGED'};
        }
        copyWrites++;
      }
      return {'status': 'OK'};
    });
    messenger.setMockMethodCallHandler(_folder, (call) async => call.method == 'currentTree'
      ? grantTree == null
          ? {'status': 'FOLDER_REQUIRED'}
          : {'status': 'OK', 'tree': grantTree, 'generation': grantGeneration}
      : {
      'items': [
        {'name': 'Budget.xlsx', 'directory': false, 'openKey': 'a' * 64},
        {'name': 'Archive Budget.xlsx', 'directory': false, 'openKey': 'a' * 64},
      ],
    });
    messenger.setMockMethodCallHandler(_doc, (call) async => {'status': 'OK'});
  });

  tearDown(() async {
    await events.close();
  });

  test('voice exact open uses the shared Office session', () async {
    final w = make();
    final out = await w.openExactFromVoice('Budget.xlsx');
    expect(out, isA<DocDone>());
    expect(w.isOffice, isTrue);
    expect(w.phase, DocPhase.open);
    expect(office.single.method, 'open');
    expect((office.single.arguments as Map)['name'], 'Budget.xlsx');
  });

  test('planner resolves a spoken name, presents, and edits the same workbook', () async {
    final w = make();
    final tools = HaleyDocumentTools(w);
    expect(tools.eligibleActions, containsAll(<String>['doc_list', 'doc_open']));
    expect(tools.eligibleActions, isNot(contains('doc_set_cell')));
    expect(tools.plannerPrompt, isNot(contains('doc_set_cell')));
    final open = TaskStep.tryParse(
      '{"action":"doc_open","params":{"name":"budget"}}',
    )!;
    var shown = false;
    final opened = await tools.run(open, presentOfficeEditor: (workspace) async {
      shown = identical(workspace, w) && workspace.source?.name == 'Budget.xlsx';
      return shown;
    });
    expect(opened.ok, isTrue);
    expect(shown, isTrue);
    expect(tools.eligibleActions, contains('doc_set_cell'));
    expect(tools.plannerPrompt, isNot(contains('doc_translate')));
    expect(tools.observe(compact: true), contains('Budget.xlsx'));
    final result = await tools.run(TaskStep.tryParse(
      '{"action":"doc_set_cell","params":{"cell":"B7","value":"125"}}',
    )!);
    expect(result.ok, isTrue);
    expect(office.map((m) => m.method), contains('uno'));
  });

  test('only a directly verified document effect can end the loop early', () async {
    final w = make();
    final tools = HaleyDocumentTools(w);
    final open = TaskStep.tryParse('{"action":"doc_open","params":{"name":"Budget.xlsx"}}')!;
    expect(tools.verifiedTerminal('Open Budget.xlsx', open), false);
    await tools.run(open);
    expect(tools.verifiedTerminal('Open Budget.xlsx', open), true);
    expect(tools.verifiedTerminal('Open Budget.xlsx and tell me about it', open), false);
    final cell = TaskStep.tryParse('{"action":"doc_set_cell","params":{"cell":"B7","value":"125"}}')!;
    await tools.run(cell);
    expect(tools.verifiedTerminal('Change cell B7 to 125', cell), false);
  });

  test('close name requires choosing, and no guessed workbook opens', () async {
    final tools = HaleyDocumentTools(make());
    final result = await tools.run(TaskStep.tryParse(
      '{"action":"doc_open","params":{"name":"archive"}}',
    )!);
    expect(result.waitForOwner, isTrue);
    expect(result.note, contains('Archive Budget.xlsx'));
    expect(office, isEmpty);
  });

  test('planner presents the same Office session before continuing', () async {
    final w = make();
    final tools = HaleyDocumentTools(w);
    final open = TaskStep.tryParse(
      '{"action":"doc_open","params":{"name":"Budget.xlsx"}}',
    )!;
    final result = await tools.run(open, presentOfficeEditor: (session) async {
      expect(session, same(w));
      expect(session.source?.name, 'Budget.xlsx');
      expect(office.single.method, 'open');
      return true;
    });
    expect(result.ok, isTrue);
    expect(result.waitForOwner, isFalse);
  });

  test('planner stops for owner when the editor cannot be presented', () async {
    final w = make();
    final tools = HaleyDocumentTools(w);
    final open = TaskStep.tryParse(
      '{"action":"doc_open","params":{"name":"Budget.xlsx"}}',
    )!;
    final result = await tools.run(open, presentOfficeEditor: (_) async => false);
    expect(result.ok, isFalse);
    expect(result.waitForOwner, isTrue);
    expect(result.note, contains('editor is not visible'));
    expect(office.single.method, 'open');
  });

  test('an interrupted planner step cannot write a cell or save a copy', () async {
    final w = make();
    final tools = HaleyDocumentTools(w);
    await w.openExactFromVoice('Budget.xlsx');
    final cell = TaskStep.tryParse(
      '{"action":"doc_set_cell","params":{"cell":"B7","value":"125"}}',
    )!;
    var current = true;
    messenger.setMockMethodCallHandler(_office, (call) async {
      office.add(call);
      if (call.method == 'uno' &&
          (call.arguments as Map)['command'] == '.uno:GoToCell') {
        current = false;
      }
      return {'status': 'OK'};
    });
    final edit = await tools.run(cell, stillActive: () => current);
    expect(edit.ok, isFalse);
    expect(office.where((call) =>
        call.method == 'uno' &&
        (call.arguments as Map)['command'] == '.uno:EnterString'), isEmpty);
    final save = TaskStep.tryParse(
      '{"action":"doc_save","params":{"format":"xlsx"}}',
    )!;
    var active = true;
    final request = await tools.run(save, stillActive: () => active);
    expect(request.waitForOwner, isTrue);
    active = false;
    expect(await tools.ownerReply('yes'), isNull);
    expect(office.where((call) => call.method == 'saveCopy'), isEmpty);
  });

  test('a refused open keeps the editor that is already open', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    openReply = (_) => {'status': 'NOT_DOCUMENT'};
    final out = await w.open(fromFolder: 'Missing.xlsx');
    expect(out, isA<DocFailed>());
    expect(w.phase, DocPhase.open);
    expect(w.source?.name, 'Budget.xlsx');
    expect(w.status, contains('Budget.xlsx is still open'));
  });

  test('an engine that cannot start on this phone says so and leaves the file unchanged', () async {
    for (final (code, words) in [('ENGINE_UNAVAILABLE', 'could not start on this phone'), ('LOW_MEMORY', 'not enough free memory')]) {
      final w = make();
      openReply = (_) => {'status': code};
      final out = await w.open(fromFolder: 'Budget.xlsx');
      expect(out, isA<DocFailed>());
      expect(out.spoken, contains(words));
      expect(out.spoken, contains('unchanged'));
      expect(copyWrites, 0);
    }
  });

  test('an engine failure after the earlier document closed does not claim it is still open', () async {
    for (final code in ['ENGINE_UNAVAILABLE', 'LOW_MEMORY', 'ENGINE_STOPPED', 'ENGINE_TIMEOUT']) {
      final w = make();
      openReply = (name) => {'status': 'OK', 'name': name, 'kind': 'xlsx'};
      await w.open(fromFolder: 'Budget.xlsx');
      expect(w.source?.name, 'Budget.xlsx');
      openReply = (_) => {'status': code};
      final out = await w.open(fromFolder: 'Archive Budget.xlsx');
      expect(out, isA<DocFailed>());
      expect(out.spoken, contains('unchanged'));
      expect(w.status, isNot(contains('still open')), reason: code);
      expect(w.source, isNull, reason: code);
      expect(copyWrites, 0);
    }
  });

  test('the engine own guidance about an old WebView is passed on', () async {
    final w = make();
    openReply = (_) => {'status': 'FAILED', 'message': 'Office documents need a newer Android System WebView (this phone has version 90).'};
    final out = await w.open(fromFolder: 'Budget.xlsx');
    expect(out.spoken, contains('newer Android System WebView'));
  });

  test('duplicate names ask for the exact file', () async {
    final w = make();
    openReply = (_) => {'status': 'AMBIGUOUS_DOCUMENT'};
    final out = await w.open(fromFolder: 'Budget.xlsx');
    expect(out.spoken, contains('More than one file has that name'));
  });

  test('change cell B7 to 125 goes to the cell, then enters the value', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    office.clear();
    final out = await w.officeSetCell('b7', '125');
    expect(out, isA<DocDone>());
    expect(office.map((c) => (c.arguments as Map)['command']).toList(), [
      '.uno:GoToCell',
      '.uno:EnterString',
    ]);
    expect((office.last.arguments as Map)['args'], contains('125'));
  });

  test('owner input in the editor takes over and stops Haley edits', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    events.add({'event': 'ownerInput'});
    await pumpEventQueue();
    expect(w.takenOver, isTrue);
    office.clear();
    final out = await w.officeSetCell('B7', '125');
    expect(out, isNot(isA<DocDone>()));
    expect(office.where((c) => c.method == 'uno'), isEmpty);
  });

  for (final kind in ['xlsx', 'docx', 'pptx']) {
    test('the pause stops Haley, never the owner: a Save copy tap saves a $kind while paused', () async {
      openReply = (name) => {'status': 'OK', 'name': 'Budget.$kind', 'kind': kind};
      final w = make();
      await w.open(fromFolder: 'Budget.xlsx');
      events.add({'event': 'ownerInput'});
      await pumpEventQueue();
      expect(w.takenOver, isTrue);
      final format = kind == 'xlsx' ? kind : 'pdf'; // the copy kinds this fixture's file offers
      // Her own save, or a spoken one, is told how to go on; nothing is written.
      final spoken = await w.prepareNewSave(format);
      expect(spoken, isA<DocFailed>());
      expect(spoken.spoken, contains('Tap a Save copy button'));
      expect(copyWrites, 0);
      // The owner's tap on the page's Save copy, then on the save dialog: saved, still paused.
      final approval = await w.prepareNewSave(format, owner: true);
      expect(approval, isA<DocConfirm>(), reason: approval.spoken);
      expect(await w.confirm((approval as DocConfirm).token, ConfirmationSource.onScreenTap), isA<DocDone>());
      expect(copyWrites, 1);
      expect(w.takenOver, isTrue, reason: 'saving is not resuming');
      // A spoken yes during the pause is told how to go on, never saved by her.
      final again = await w.prepareNewSave(format, owner: true) as DocConfirm;
      final voiced = await w.confirm(again.token, ConfirmationSource.dedicatedConfirmTurn);
      expect(voiced.spoken, contains('Tap a Save copy button'));
      expect(copyWrites, 1);
    });
  }

  test('Resume Haley on the card hands the document back here too', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    events.add({'event': 'ownerInput'});
    await pumpEventQueue();
    expect(w.takenOver, isTrue);
    events.add({'event': 'assistantResumed', 'sessionId': w.officeSessionId});
    await pumpEventQueue();
    expect(w.takenOver, isFalse);
    expect(w.status, contains('Resumed'));
  });

  test('typed or spoken resume hands a touched document back; a plain resume only then', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    expect(await HaleyIntercepts.documentControl('resume', w), isNull); // not in control: music keeps it
    events.add({'event': 'ownerInput'});
    await pumpEventQueue();
    expect(w.takenOver, isTrue);
    expect(await HaleyIntercepts.documentControl('play some jazz', w), isNull);
    expect(await HaleyIntercepts.documentControl('Resume', w), contains('Resumed'));
    expect(w.takenOver, isFalse);
    expect(await HaleyIntercepts.documentControl('take over the spreadsheet', w), contains('You have control'));
    expect(office.where((c) => c.method == 'pauseAssistant'), isNotEmpty);
    expect(await HaleyIntercepts.documentControl('resume', w), contains('Resumed'));
    expect(await HaleyIntercepts.documentControl('let me edit', w), contains('You have control'));
    expect(await HaleyIntercepts.documentControl('resume the document', w), contains('Resumed'));
    expect(w.takenOver, isFalse);
  });

  test('"type ..." goes into an open document only while the owner works in it', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    addTearDown(() => HaleyDocumentWorkspace.inFront = () => false);
    // A document open behind another app's text box: the box keeps "type ...".
    HaleyDocumentWorkspace.inFront = () => false;
    office.clear();
    expect(await HaleyIntercepts.documentControl('type hello there', w), isNull);
    expect(office.where((c) => c.method == 'uno'), isEmpty);
    // The document in front: it gets the words, with no model.
    HaleyDocumentWorkspace.inFront = () => true;
    expect(await HaleyIntercepts.documentControl('type hello there', w), 'Typed it.');
    final sent = office.where((c) => c.method == 'uno').single;
    expect('${(sent.arguments as Map)['command']}', '.uno:InsertText');
    expect('${(sent.arguments as Map)['args']}', contains('hello there'));
    // A cell edit names its target, so it needs no front check.
    HaleyDocumentWorkspace.inFront = () => false;
    office.clear();
    expect(await HaleyIntercepts.documentControl('change cell B3 to 7', w), isNotNull);
    expect(office.where((c) => c.method == 'uno'), isNotEmpty);
  });

  test('a view-only document says so, and Edit, "let me edit" and her own edits say why, not a failure', () async {
    openReply = (name) => {'status': 'OK', 'name': name, 'kind': 'pptx', 'viewOnly': true};
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    expect(w.officeViewOnly, isTrue);
    expect(w.status, contains("Editing slides isn't available in the 32-bit version yet"));
    expect(w.status, isNot(contains('tap Edit')));
    messenger.setMockMethodCallHandler(_office, (call) async {
      if (call.method == 'session') return {'status': 'OK', 'sessionId': 1, 'name': 'Budget.xlsx', 'viewOnly': true};
      return {'status': 'VIEW_ONLY'};
    });
    expect((await w.pauseForOwner()).spoken, HaleyDocumentWorkspace.slidesViewOnlySays);
    expect((await w.officeSetCell('B3', '7')).spoken, HaleyDocumentWorkspace.slidesViewOnlySays);
    // No copy in the slide format, and no undo or redo: only a PDF while it works.
    expect(w.saveFormats, HaleyDocumentWorkspace.slidesViewOnlyPdf ? ['pdf'] : isEmpty);
    expect(w.prepareSave('xlsx').spoken, HaleyDocumentWorkspace.slidesNoCopySays);
    expect((await w.prepareNewSave('xlsx')).spoken, HaleyDocumentWorkspace.slidesNoCopySays);
    expect((await w.officeUndo()).spoken, HaleyDocumentWorkspace.slidesNoUndoSays);
    expect((await w.officeRedo()).spoken, HaleyDocumentWorkspace.slidesNoUndoSays);
    expect((await w.officeFind('picnic')).spoken, HaleyDocumentWorkspace.slidesOnlyViewSays);
    expect((await w.officeReadSelection()).spoken, HaleyDocumentWorkspace.slidesOnlyViewSays);
    expect((await w.prepareNewSave('pdf')).spoken, HaleyDocumentWorkspace.slidesNoCopySays);
  });

  test('one shared session: commands name it, the other engine\'s document is adopted, not reopened', () async {
    openReply = (name) => {'status': 'OK', 'name': name, 'kind': 'xlsx', 'sessionId': 4};
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    expect(w.officeSessionId, 4);
    office.clear();
    await w.officeSetCell('B3', '7');
    expect(office.where((c) => c.method == 'uno').every((c) => (c.arguments as Map)['sessionId'] == 4), isTrue);
    // The card engine opened another document (session 5) with an unsaved edit and the owner editing.
    messenger.setMockMethodCallHandler(_office, (call) async {
      office.add(call);
      if (call.method == 'session') {
        return {'status': 'OK', 'sessionId': 5, 'name': 'Talk.pptx', 'kind': 'pptx',
          'modified': true, 'ready': true, 'page': 2, 'pages': 9, 'ownerHold': true};
      }
      return {'status': 'OK'};
    });
    office.clear();
    events.add({'event': 'modified', 'value': true, 'sessionId': 5});
    await pumpEventQueue();
    expect(w.source?.name, 'Talk.pptx');
    expect(w.officeSessionId, 5);
    expect(w.officeModified, isTrue);
    expect(w.takenOver, isTrue);
    expect(w.officePage, 2);
    expect(office.where((c) => c.method == 'open'), isEmpty);
    // Full screen asks for that exact session; a stale one is refused.
    expect(await w.adoptOffice(5), isTrue);
    expect(await w.adoptOffice(4), isFalse);
  });

  test('only a confirmed edit is said as done; a cell is read back', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    HaleyDocumentWorkspace.inFront = () => true;
    addTearDown(() => HaleyDocumentWorkspace.inFront = () => false);
    var reply = <String, Object?>{'status': 'OK', 'confirmed': false};
    var cellText = '7.00';
    messenger.setMockMethodCallHandler(_office, (call) async {
      office.add(call);
      if (call.method == 'uno') return reply;
      if (call.method == 'selectedText') return {'status': 'OK', 'text': cellText};
      if (call.method == 'session') return {'status': 'OK', 'sessionId': 1, 'name': 'Budget.xlsx'};
      return {'status': 'OK'};
    });
    expect(await HaleyIntercepts.documentControl('type hello', w), contains("couldn't verify it"));
    expect((await w.officeSetCell('B3', '7')).spoken, 'Changed B3 to 7.');
    cellText = '=A1';
    expect((await w.officeSetCell('B3', '7')).spoken, contains("couldn't verify it"));
    reply = {'status': 'NO_CHANGE'};
    expect(await HaleyIntercepts.documentControl('type hello', w), "I couldn't verify a change.");
  });

  test('owner input after resume takes over again (post-resume touch)', () async {
    // Regression for the seq652 diagnostic: after Resume clears the
    // paused state, the next ownerInput event must reassert takeover.
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    events.add({'event': 'ownerInput'});
    await pumpEventQueue();
    expect(w.takenOver, isTrue);
    expect(await w.resume(), isA<DocDone>());
    expect(w.takenOver, isFalse);
    events.add({'event': 'ownerInput'});
    await pumpEventQueue();
    expect(w.takenOver, isTrue);
    office.clear();
    expect(await w.officeSetCell('B7', '125'), isNot(isA<DocDone>()));
    expect(office.where((c) => c.method == 'uno'), isEmpty);
  });

  test('losing the visible voice turn during navigation skips the cell write', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    office.clear();
    var checks = 0;
    final out = await w.officeSetCell('B7', '125', stillActive: () => ++checks == 1);
    expect(out, isA<DocFailed>());
    expect(office.map((c) => (c.arguments as Map)['command']), ['.uno:GoToCell']);
  });

  test('spoken cell edits do not dispatch to a non-spreadsheet', () async {
    final w = make();
    await w.open(fromFolder: 'Memo.docx');
    office.clear();
    expect(await w.officeSetCell('B7', '125'), isA<DocFailed>());
    expect(office, isEmpty);
  });

  test('native takeover refusal prevents write until resume is acknowledged', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    office.clear();
    var allowResume = false;
    messenger.setMockMethodCallHandler(_office, (call) async {
      office.add(call);
      if (call.method == 'resumeAssistant') {
        return {'status': allowResume ? 'OK' : 'NOT_OPEN'};
      }
      return {'status': 'TAKEN_OVER'};
    });
    expect(await w.officeSetCell('B7', '125'), isA<DocFailed>());
    expect(office.length, 1);
    expect(w.takenOver, isTrue);
    expect(await w.resume(), isA<DocFailed>());
    expect(w.takenOver, isTrue);
    allowResume = true;
    expect(await w.resume(), isA<DocDone>());
    expect(w.takenOver, isFalse);
  });

  test('a document closed on another engine no longer blocks the next one, heard or not', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    events.add({'event': 'modified', 'value': true, 'sessionId': 1});
    await pumpEventQueue();
    expect(w.officeModified, isTrue);
    // Heard: Close and Discard on Haley's screen ends the session for every engine.
    openedSession = 0;
    events.add({'event': 'closed', 'sessionId': 1});
    await pumpEventQueue();
    expect(w.isOffice, isFalse);
    expect((await w.open(fromFolder: 'Budget.xlsx')).spoken, isNot(contains('Save or close')));
    // Not heard: the decision asks the editor itself.
    events.add({'event': 'modified', 'value': true, 'sessionId': 1});
    await pumpEventQueue();
    expect(w.officeModified, isTrue);
    openedSession = 0;
    final next = await w.open(fromFolder: 'Archive Budget.xlsx');
    expect(next.spoken, isNot(contains('Save or close')));
    expect(office.where((c) => c.method == 'open').length, 3);
  });

  test('a hold or resume from another engine reaches this one', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    events.add({'event': 'ownerInput', 'sessionId': 1});
    await pumpEventQueue();
    expect(w.takenOver, isTrue);
    events.add({'event': 'assistantResumed', 'sessionId': 1});
    await pumpEventQueue();
    expect(w.takenOver, isFalse);
    // Its own resume is not undone by the editor's echo of it.
    events.add({'event': 'ownerInput', 'sessionId': 1});
    await pumpEventQueue();
    final resumed = w.resume();
    events.add({'event': 'assistantResumed', 'sessionId': 1});
    expect(await resumed, isA<DocDone>());
    expect(w.takenOver, isFalse);
  });

  test('Haley offers the first free name for a copy she names, and never replaces one', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    freeName = 'Budget (edited 2)';
    final approval = await w.prepareNewSave('xlsx') as DocConfirm;
    expect(approval.spoken, contains('Budget (edited 2).xlsx'));
    expect(await w.confirm(approval.token, ConfirmationSource.onScreenTap), isA<DocDone>());
    final args = office.lastWhere((call) => call.method == 'saveCopy').arguments as Map;
    expect(args['name'], 'Budget (edited 2).xlsx');
    final ask = office.lastWhere((call) => call.method == 'freeName').arguments as Map;
    expect(ask, {'base': 'Budget (edited)', 'format': 'xlsx'});
  });

  test('Office editing remains available without a writable copy destination', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    grantTree = null;
    expect(await w.officeSetCell('B7', '125'), isA<DocDone>());
    final out = await w.prepareNewSave('xlsx');
    expect(out, isA<DocFailed>());
    expect(out.spoken, contains('Permissions'));
    expect(copyWrites, 0);
  });

  test('Office refuses a changed grant for an already approved destination', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    final approval = await w.prepareNewSave('xlsx') as DocConfirm;
    grantGeneration++; // Regrant of the very same tree is a different approval.
    final result = await w.confirm(approval.token, ConfirmationSource.onScreenTap);
    expect(result, isA<DocFailed>());
    expect(result.spoken.toLowerCase(), contains('folder changed'));
    expect(copyWrites, 0);
    final args = office.lastWhere((call) => call.method == 'saveCopy').arguments as Map;
    expect(args['expectTree'], 'content://fixture/tree/office');
    expect(args['expectGeneration'], 8);
  });

  test('Office PDF copy does not require a separate plain-text draft', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    expect(w.text, isNull);
    final approval = await w.prepareNewSave('pdf') as DocConfirm;
    expect(copyWrites, 0);
    expect(await w.confirm(approval.token, ConfirmationSource.onScreenTap), isA<DocDone>());
    expect(copyWrites, 1);
  });

  test('"save a copy as Fruit check.xlsx" uses the name said', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    final tools = HaleyDocumentTools(w);
    expect(HaleyDocumentTools.wantsCopyReview('save a copy as Fruit check.xlsx'), isTrue);
    final r = await tools.copyReview('save a copy as Fruit check.xlsx', active: () => true);
    expect(r?.note, contains('Fruit check'));
  });

  test('the held open document comes back by name, with no reload and the hold kept', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    w.takeOver();
    office.clear();
    final again = await w.openByName('Budget.xlsx');
    expect(again, isA<DocDone>());
    expect(again.spoken, contains('you still have control'));
    expect(w.takenOver, isTrue);
    expect(office.where((c) => c.method == 'open'), isEmpty);
    // A different document while held still follows the hold.
    expect(await w.openByName('Other.xlsx'), isA<DocFailed>());
  });

  test('a held document is never taken for another type of the same name', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    w.takeOver();
    office.clear();
    // Said without a type, it is the open one.
    expect(await w.openByName('budget'), isA<DocDone>());
    // Another type of the same name is another file: it follows the hold, nothing reopens.
    expect(await w.openByName('Budget.docx'), isA<DocFailed>());
    expect(await w.openByName('Budget.ods'), isA<DocFailed>());
    expect(office.where((c) => c.method == 'open'), isEmpty);
    expect(w.takenOver, isTrue);
  });

  test('a file name said with its type must be the open file itself', () async {
    final w = make();
    await w.open(fromFolder: 'A-B.xlsx');
    w.takeOver();
    office.clear();
    expect(await w.openByName('A_B.xlsx'), isNot(isA<DocDone>()));
    expect(await w.openByName('a-b.XLSX'), isA<DocDone>());
    expect(office.where((c) => c.method == 'open'), isEmpty);
  });

  test('a name with nothing comparable never matches the open document', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    w.takeOver();
    expect(await w.openByName('бюджет.xlsx'), isNot(isA<DocDone>()));
  });

  test('closing Office calls the native editor and drops the session', () async {
    final w = make();
    await w.open(fromFolder: 'Budget.xlsx');
    office.clear();
    await w.close();
    expect(office.single.method, 'close');
    expect(w.source, isNull);
    expect(w.phase, DocPhase.idle);
  });

  for (final (code, words) in [
    ('NAME_CHANGED', 'would not keep the name'),
    ('WRITE_FAILED', 'removed it. Nothing was saved'),
    ('CLEANUP_FAILED', 'could not remove the incomplete new file'),
    ('CELL_NOT_ENTERED', 'Your text is still in the document'),
  ]) {
    test('a $code copy is reported as not saved', () async {
      final w = make();
      await w.open(fromFolder: 'Budget.xlsx');
      messenger.setMockMethodCallHandler(_office, (call) async {
        office.add(call);
        return call.method == 'saveCopy' ? {'status': code} : {'status': 'OK'};
      });
      final ask = await w.prepareNewSave('xlsx', name: 'Budget copy');
      expect(ask, isA<DocConfirm>());
      final out = await w.confirm(
        (ask as DocConfirm).token,
        ConfirmationSource.onScreenTap,
      );
      expect(out, isA<DocFailed>());
      expect(out.spoken, contains(words));
      expect(out.spoken, isNot(contains('Saved')));
    });
  }

  test('an open that lost the session reports it was closed', () async {
    final w = make();
    openReply = (_) => {'status': 'CLOSED'};
    final out = await w.open(fromFolder: 'Budget.xlsx');
    expect(out.spoken, contains('closed before it finished opening'));
  });
}
