// New documents with content: routing (both engines share HaleyDocumentTools.routesGoal),
// the Word file Haley builds itself, and the read-back and yes before anything is saved.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_media_tools.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_picture_tools.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:private_agent/services/haley_docx.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_router.dart' show noteToAdd;
import 'package:private_agent/services/routine_dispatch.dart' show ConfirmationSource;

const _doc = MethodChannel('test/new-doc-document');
const _folder = MethodChannel('test/new-doc-folder');

void main() {
  // A new or edited document left unsaved by one test is not the next test's (Dec 29 guard).
  setUp(() async {
    if (HaleyDocumentWorkspace.instance.unsavedWork) await HaleyDocumentWorkspace.instance.close(discard: true);
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  HaleyDocumentTools tools() =>
      HaleyDocumentTools(HaleyDocumentWorkspace(document: _doc, folder: _folder));

  test('create, write, make or draft with any document noun goes to the document tools', () {
    final t = tools();
    for (final said in [
      'write a short document about how to care for a houseplant',
      'Write a letter to my landlord about the broken heater.',
      'please draft a cover letter for a barista job',
      'Can you make me a packing list for a beach trip?',
      'create a report on my monthly spending',
      'write an essay about the history of tea',
      'make a two page story about a dragon',
      'Draft a memo to the team about Friday',
      'Haley, write a document about solar panels',
      'could you write me a short note to the neighbours about the party',
      'type up a page about my grandmother',
      'compose a letter of complaint to the airline',
      'create document about dog training',
      'make a list of ten birthday gift ideas',
      'write my report about the school trip',
      'write up the meeting notes as a report',
      'make a pdf about watering ferns',
      'create a one page PDF on knots',
    ]) {
      expect(HaleyDocumentTools.newDocumentGoal(said), isTrue, reason: said);
      expect(t.routesGoal(said), isTrue, reason: said);
      expect(t.wants(said), isTrue, reason: said);
    }
  });

  test('look-alikes keep their own routes', () {
    final t = tools();
    for (final said in [
      'write a text to Sam',
      'make a picture of a cat',
      'make a note of that',
      'take a note that the boiler code is 4471',
      'write a note saying buy milk',
      'make a shopping list',
      'add eggs to my to do list',
      'write me a song about rain',
      'make a web page about cats',
      'draft a message to mom saying I am late',
      'compose an email to Ann',
      'write a python script that sorts numbers',
      'make a playlist of jazz',
      'tell me a story',
      'what is a good way to write a letter',
      'write down my parking spot',
      'create a reminder for 5 pm',
    ]) {
      expect(HaleyDocumentTools.newDocumentGoal(said), isFalse, reason: said);
      expect(t.routesGoal(said), isFalse, reason: said);
    }
    expect(HaleyDocumentTools.newDocumentGoal('make a pdf of this page'), isFalse, reason: 'a copy of what is open');
    // The note look-alikes are the notes route's, not lost.
    expect(noteToAdd('make a note of that'), isNotNull);
    expect(noteToAdd('write a note saying buy milk'), isNotNull);
  });

  test('pictures, songs, web pages and folder lists keep their routes over documents', () {
    final t = tools();
    for (final said in [
      'make a picture of a letter',
      'draw a picture of my story',
      'make me a song about a love letter',
      'sing a song about my report card',
      'build a website for my essay',
      'make a web page about my story',
      'make a list of the files in my folder',
    ]) {
      expect(HaleyDocumentTools.newDocumentGoal(said), isFalse, reason: 'precedence: $said');
    }
    for (final said in ['write a letter about music', 'write a report on song birds', 'draft a memo about the web page']) {
      expect(HaleyDocumentTools.newDocumentGoal(said), isTrue, reason: said);
      expect(t.routesGoal(said), isTrue, reason: said);
    }
  });

  test('a list or story made with no word of a file asks first', () {
    for (final said in ['make a list of ten birthday gift ideas', 'create a story about a dragon', 'Can you make me a packing list for a beach trip?']) {
      expect(HaleyDocumentTools.needsClarifying(said), isTrue, reason: said);
    }
    for (final said in ['write a story about a dragon', 'make a packing list document', 'create a report on spending',
        'make a list of gift ideas and save it in my folder', 'write a letter to my landlord']) {
      expect(HaleyDocumentTools.needsClarifying(said), isFalse, reason: said);
    }
  });

  group('new document with content', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> folderCalls;
    late Object? Function(MethodCall) folderReply;
    late DateTime now;
    var tree = 'content://tree/primary%3ADocuments%2FHaley';
    var generation = 1;

    setUp(() {
      folderCalls = [];
      folderReply = (_) => {'status': 'OK', 'uri': 'content://tree/doc/Houseplant%20Care.docx'};
      now = DateTime(2026, 12, 7, 18);
      messenger.setMockMethodCallHandler(_folder, (call) async {
        // The approved folder the read-back names (native currentTree).
        if (call.method == 'currentTree') return {'status': 'OK', 'tree': tree, 'generation': generation};
        folderCalls.add(call);
        return folderReply(call);
      });
      messenger.setMockMethodCallHandler(_doc, (call) async => null); // no haley/document bridge (headless)
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(_folder, null);
      messenger.setMockMethodCallHandler(_doc, null);
    });

    final wsOf = Expando<HaleyDocumentWorkspace>();
    HaleyDocumentTools writerTools(HaleyDocumentWorkspace ws) {
      final t = HaleyDocumentTools(ws)
        ..writer = (about, title) async => 'Houseplant Care\nWater when the top inch is dry.\n- Bright, indirect light\n- Drain the saucer';
      wsOf[t] = ws;
      return t;
    }

    // Each write here is a fresh request: the earlier unsaved draft is discarded first, as the
    // owner would on the Close question (since Dec 29 a draft is never replaced unasked).
    Future<DocToolResult> write(HaleyDocumentTools t, {String format = '', String title = 'Houseplant Care'}) async {
      final ws = wsOf[t];
      if (ws != null && ws.unsavedWork) await ws.close(discard: true);
      return t.run(TaskStep.tryParse(jsonEncode({
          'action': 'doc_write',
          'params': {'about': 'write a short document about how to care for a houseplant', 'title': title, 'format': format},
        }))!);
    }

    test('reads back the file and folder, saves a real docx only after yes, with news', () async {
      final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now);
      final t = writerTools(ws);
      expect(t.eligibleActions, contains('doc_write'));
      expect(t.plannerPrompt, contains('doc_write'));
      final r = await write(t);
      expect(r.ok, isTrue);
      expect(r.waitForOwner, isTrue);
      expect(r.note, contains('"Houseplant Care.docx" in your Haley folder'));
      expect(r.note, contains('nothing is replaced'));
      expect(folderCalls, isEmpty, reason: 'nothing is written before the yes');
      expect(t.hasPendingReply, isTrue);

      final out = await t.ownerReply('yes');
      expect(out, isA<DocDone>());
      expect(out!.spoken, 'Saved Houseplant Care.docx in your Haley folder.');
      final done = out as DocDone;
      expect(done.result, {
        'kind': 'document',
        'id': 'content://tree/doc/Houseplant%20Care.docx',
        'title': 'Houseplant Care',
        'name': 'Houseplant Care.docx',
      });
      expect(folderCalls.single.method, 'createFile');
      final args = folderCalls.single.arguments as Map;
      expect(args['folder'], '');
      expect(args['name'], 'Houseplant Care.docx');
      expect(args['mime'], HaleyDocx.mime);
      expect(args['expectTree'], tree, reason: 'the commit is bound to the folder that was read back');
      final bytes = args['bytes'] as Uint8List;
      expect(bytes.sublist(0, 4), [0x50, 0x4B, 0x03, 0x04]); // a ZIP
      final asText = utf8.decode(bytes, allowMalformed: true);
      for (final part in ['[Content_Types].xml', '_rels/.rels', 'word/document.xml', 'docProps/core.xml']) {
        expect(asText, contains(part));
      }
      expect(asText, contains('Water when the top inch is dry.'));
      expect(asText, contains('• Bright, indirect light'));
      expect('Houseplant Care'.allMatches(RegExp(r'<w:body>.*</w:body>').stringMatch(asText)!).length, 1,
          reason: 'the repeated title line is written once');
      expect(t.hasPendingReply, isFalse);
    });

    test('a name already in the folder is refused, never overwritten', () async {
      folderReply = (_) => {'status': 'NAME_TAKEN'};
      final t = writerTools(HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now));
      await write(t, format: 'txt');
      final out = await t.ownerReply('yes save it');
      expect(out, isA<DocFailed>());
      expect(out!.spoken, contains('already in your Haley folder, so I saved nothing'));
      expect((folderCalls.single.arguments as Map)['mime'], 'text/plain');
    });

    test('locked phone says it needs unlocking; no saves without yes or after 60 seconds', () async {
      folderReply = (_) => {'status': 'LOCKED'};
      final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now);
      final t = writerTools(ws);
      await write(t);
      expect((await t.ownerReply('yes'))!.spoken, 'Unlock the phone so I can save. Nothing was saved.');

      await write(t);
      expect((await t.ownerReply('no'))!.spoken, contains('did not save'));
      expect(await t.ownerReply('yes'), isNull, reason: 'a later yes never saves');

      final ready = ws.prepareSave('docx');
      now = now.add(const Duration(seconds: 61));
      final late = await ws.confirm((ready as DocConfirm).token, ConfirmationSource.dedicatedConfirmTurn);
      expect(late.spoken, 'That request expired. Ask again.');
      expect(folderCalls.length, 1, reason: 'only the first, locked attempt reached the folder');
    });

    test('a PDF is made from the card too, through the same folder writer', () async {
      final home = HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now);
      final t = writerTools(home);
      final r = await write(t, format: 'pdf');
      expect(r.note, contains('"Houseplant Care.pdf"'));
      expect(home.saveFormats, ['docx', 'txt', 'pdf']);
      await t.ownerReply('yes');
      final sent = folderCalls.lastWhere((c) => c.method == 'createFile').arguments as Map;
      expect((sent['name'], sent['mime'], sent['pdfFromText']), ('Houseplant Care.pdf', 'application/pdf', true));
    });

    test('only a whole yes saves: a yes with another request in it, or another turn, does not', () async {
      for (final yes in ['yes', 'ok go ahead', 'yeah, do it', 'okay thanks']) {
        expect(HaleyDocumentTools.isOwnerYes(yes.toLowerCase()), isTrue, reason: yes);
      }
      // A save's own words approve a save; another action's verb approves nothing here.
      for (final yes in ['Yes save the file please', 'save it', 'yes keep it']) {
        expect(HaleyDocumentTools.isOwnerYesTo(yes.toLowerCase(), {'save', 'keep'}), isTrue, reason: yes);
      }
      for (final not in ['yes delete it', 'yes rename it', 'ok move them all', 'save it']) {
        expect(HaleyDocumentTools.isOwnerYes(not), isFalse, reason: not);
      }
      expect(HaleyDocumentTools.isOwnerYesTo('yes delete it', {'save', 'keep'}), isFalse);
      expect(HaleyDocumentTools.isOwnerYesTo('yes rename it', {'rename'}), isTrue);
      for (final not in ['yes, and play some music', 'yes what time is it', 'ok open youtube', 'save it as Ferns',
          'yesterday', 'sure thing tell me a joke', 'no', 'do not save it']) {
        expect(HaleyDocumentTools.isOwnerYes(not.toLowerCase()), isFalse, reason: not);
      }
      final t = writerTools(HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now));
      await write(t);
      expect((await t.ownerReply('yes, and play some music')), isNull);
      expect(t.hasPendingReply, isFalse, reason: 'any other answer drops the read-back');
      expect(await t.ownerReply('yes'), isNull, reason: 'a later yes never saves');

      // A read-back heard by one queue step is not confirmed by another step or a plain turn.
      final stepA = Object(), stepB = Object();
      await runZoned(() => write(t), zoneValues: {HaleyDocumentTools.turnKey: stepA});
      expect(await runZoned(() => t.ownerReply('yes'), zoneValues: {HaleyDocumentTools.turnKey: stepB}), isNull);
      expect(await t.ownerReply('yes'), isNull);
      expect(t.hasPendingReply, isTrue, reason: 'another turn leaves it waiting for its own step');
      final out = await runZoned(() => t.ownerReply('yes'), zoneValues: {HaleyDocumentTools.turnKey: stepA});
      expect(out, isA<DocDone>());
      expect(folderCalls.where((c) => c.method == 'createFile'), hasLength(1));
    });

    test('"save it as" after a taken name reads back that exact name again; never overwrites', () async {
      var taken = true;
      folderReply = (call) => taken ? {'status': 'NAME_TAKEN'} : {'status': 'OK', 'uri': 'content://tree/doc/Fern%20Notes.txt'};
      final t = writerTools(HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now));
      await write(t, format: 'txt');
      expect((await t.ownerReply('yes'))!.spoken, contains('already in your Haley folder, so I saved nothing'));
      expect(t.canSaveAs, isTrue);
      expect(HaleyDocumentTools.saveAsName('Save it as Fern Notes'), 'Fern Notes');

      final again = await t.ownerReply('save it as fern notes', said: 'Save it as Fern Notes');
      expect(again, isA<DocConfirm>());
      expect(again!.spoken, contains('Shall I save it as "Fern Notes.txt" in your Haley folder?'));
      expect(folderCalls.where((c) => c.method == 'createFile'), hasLength(1), reason: 'nothing written before the yes');
      expect((await t.ownerReply('save it as a/b', said: 'save it as a/b'))!.spoken, contains('characters a file cannot use'));
      expect(t.hasPendingReply, isFalse);

      await t.ownerReply('save it as fern notes', said: 'Save it as Fern Notes');
      taken = false;
      final saved = await t.ownerReply('yes');
      expect(saved, isA<DocDone>());
      final names = [for (final c in folderCalls.where((c) => c.method == 'createFile')) (c.arguments as Map)['name']];
      expect(names, ['Houseplant Care.txt', 'Fern Notes.txt'], reason: 'no automatic rename, no overwrite');
      expect(t.canSaveAs, isFalse, reason: 'saved once; no second copy');
    });

    test('a read-back is answered only after it was shown, and only in its own Home session', () async {
      final t = writerTools(HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now))
        ..requireDelivery = true;
      await write(t);
      expect(await t.ownerReply('yes'), isNull, reason: 'never returned to the card: no yes can confirm it');
      expect(t.hasPendingReply, isTrue);
      t.markDelivered();
      t.dropPending(); // as HaleyDocumentTools.endSession does when the card closes or the phone locks
      expect(t.hasPendingReply, isFalse);
      expect(t.canSaveAs, isFalse);
      await write(t);
      t.markDelivered();
      expect(await t.ownerReply('yes'), isA<DocDone>());
      expect(folderCalls.where((c) => c.method == 'createFile'), hasLength(1));
    });

    test('"save it as" is open only while the refusal is fresh; the grant generation rides along', () async {
      generation = 7;
      folderReply = (_) => {'status': 'NAME_TAKEN'};
      final t = writerTools(HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now));
      await write(t);
      await t.ownerReply('yes');
      expect((folderCalls.single.arguments as Map)['expectGeneration'], 7);
      expect(t.canSaveAs, isTrue);
      now = now.add(const Duration(seconds: 61));
      expect(t.canSaveAs, isFalse, reason: 'a draft left lying around is not a live save');
      expect(await t.ownerReply('save it as Ferns', said: 'save it as Ferns'), isNull);
    });

    test('a changed draft or a changed folder is not saved', () async {
      final ws = HaleyDocumentWorkspace(document: _doc, folder: _folder, clock: () => now);
      final t = writerTools(ws);
      await write(t);
      ws.text = '${ws.text} And one more line.';
      expect((await t.ownerReply('yes'))!.spoken, contains('changed after I read it back, so I saved nothing'));
      expect(folderCalls, isEmpty);

      await write(t);
      folderReply = (_) => {'status': 'FOLDER_CHANGED'};
      tree = 'content://tree/other';
      expect((await t.ownerReply('yes'))!.spoken, contains('folder changed after I read it back'));
      folderReply = (_) => {'status': 'UNVERIFIED'};
      await write(t);
      expect((await t.ownerReply('yes'))!.spoken, contains('could not verify the new file'));
    });

    test('the title is short and never the request', () {
      const ask = 'write a short document about how to care for a houseplant';
      expect(HaleyDocumentTools.shortTitle('', ask), 'How to Care for a Houseplant');
      expect(HaleyDocumentTools.shortTitle(ask, ask), 'How to Care for a Houseplant');
      expect(HaleyDocumentTools.shortTitle('',
          'write a letter to my landlord about the broken heater'), 'Broken Heater Letter');
      expect(HaleyDocumentTools.shortTitle('', 'make me a packing list for a beach trip'), 'Beach Trip Packing List');
      expect(HaleyDocumentTools.shortTitle('Tea: A History?', 'an essay about tea'), 'Tea A History');
    });

    test('a failed offline model saves nothing and says so', () async {
      final t = HaleyDocumentTools(HaleyDocumentWorkspace(document: _doc, folder: _folder))
        ..writer = (_, _) async => throw StateError('model not ready');
      final r = await write(t);
      expect(r.ok, isFalse);
      expect(r.note, contains('Nothing was saved'));
      expect(t.hasPendingReply, isFalse);
    });

    test('the skill book names the new-document skill for the planner', () {
      expect(HaleySkillBook.match('write a letter to my landlord about the heater')?.id, 'doc.write');
      expect(HaleySkillBook.hintFor('draft a cover letter for a barista job'), contains('doc_write'));
    });
  });

  test('the final planner prompt is budgeted as a whole: every action and the recipe fit the cap', () {
    final t = tools();
    for (final goal in [
      'write a short document about how to care for a houseplant',
      'draft a cover letter for a barista job',
      'rename all the photos in my folder',
      'open my budget spreadsheet',
    ]) {
      final hint = HaleySkillBook.hintFor(goal);
      for (final others in [<String>[], [HaleyMediaTools.prompt]]) {
        final docs = TaskExecutor.plannerDocumentGroup(t, others, hint, goal: goal);
        final system = AiService.plannerSystem([docs!, ...others], hint);
        expect(docs, contains('File writes wait for the owner; never overwrite.'));
        expect(system.length, lessThanOrEqualTo(AiService.plannerCap), reason: '$goal +${others.length}');
        // Alone, every eligible action stays; beside another group, every one this goal uses.
        final needed = others.isEmpty
            ? t.eligibleActions
            : HaleyDocumentTools.newDocumentGoal(goal)
            ? {'doc_write', 'doc_save', 'doc_list', 'doc_open'}
            : HaleyDocumentTools.folderGoal(goal)
            ? HaleyDocumentTools.folderWrites
            : {'doc_open', 'doc_list'};
        for (final action in needed.intersection(t.eligibleActions)) {
          expect(docs, contains('- $action '), reason: '$goal: $action');
        }
        if (hint != null && others.isEmpty) expect(system, endsWith(hint), reason: 'the recipe fits: $goal');
      }
    }
    // With room to spare nothing is shortened.
    expect(t.plannerPromptWithin(100000), contains('// a new document; reads back and waits for yes'));
  });

  test('worst case: every mix of screen, media, app and picture tools stays within the cap with its needed actions, or nothing is planned', () {
    final t = tools();
    final groups = [AiService.offlineScreenTools, HaleyMediaTools.prompt, HaleyAppControl.prompt, HaleyPictureTools.prompt];
    for (final goal in [
      'write a short document about how to care for a houseplant',
      'draft a cover letter for a barista job',
      'rename all the photos in my folder',
      'open my budget spreadsheet',
      'search my notes for the boiler code',
    ]) {
      expect(t.neededFor(goal), isNotEmpty, reason: goal);
      for (final hint in [HaleySkillBook.hintFor(goal), null]) {
        for (var mask = 0; mask < 16; mask++) {
          final others = [for (var i = 0; i < groups.length; i++) if (mask & (1 << i) != 0) groups[i]];
          final docs = TaskExecutor.plannerDocumentGroup(t, others, hint, goal: goal);
          if (docs == null) {
            // Refused only when even the needed actions alone cannot fit.
            expect(t.plannerPromptFitting(TaskExecutor.plannerRoomForDocuments(others, null), goal: goal), isNull);
            continue;
          }
          final system = AiService.plannerSystem([docs, ...others], hint);
          expect(system.length, lessThanOrEqualTo(AiService.plannerCap), reason: '$goal mask $mask');
          for (final action in t.neededFor(goal)) {
            expect(docs, contains('- $action '), reason: '$goal mask $mask: $action stays usable');
          }
        }
      }
    }
    // The usual pairing (documents beside media) always plans a new document.
    const write = 'write a short document about how to care for a houseplant';
    expect(TaskExecutor.plannerDocumentGroup(t, [HaleyMediaTools.prompt], HaleySkillBook.hintFor(write), goal: write),
        contains('- doc_write '));
    // No room at all: nothing, never a group without its needed action.
    expect(TaskExecutor.plannerDocumentGroup(t, ['x' * 2000], null, goal: write), isNull);
    expect(t.plannerPromptFitting(0, goal: write), isNull);
    expect(t.plannerPromptFitting(-5), isNull);
  });

  test('"as a document?": a no first, a whole choice, bound to its turn, session and expiry', () {
    final t = tools();
    var now = DateTime(2026, 12, 7, 18);
    HaleyDocumentTools.clock = () => now;
    addTearDown(() => HaleyDocumentTools.clock = DateTime.now);
    const goal = 'make a list of ten birthday gift ideas';
    expect(t.askIfDocument('write a letter to my landlord'), isNull, reason: 'says file enough: no question');
    expect(t.askIfDocument(goal), HaleyDocumentTools.clarifyQuestion);
    expect(t.clarifyAnswer('no, not a document')?.spoken, 'Okay, no document.',
        reason: 'a rejection is checked first, even when it names a document');
    expect(t.clarifying, isNull);
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('I need a file for that later'), isNull, reason: 'a bare mention of file is not a choice');
    expect(t.clarifying, isNull, reason: 'its own turn moved on: the question is gone');
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('As a document.')?.goal, goal);
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('yes')?.goal, goal, reason: 'a plain yes still works');
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('just tell me')?.spoken, 'Okay, no document.');
    // Typed from the panel's typing box, and as the phone normalized it.
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('No, just tell me')?.spoken, 'Okay, no document.');
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('no tell me')?.spoken, 'Okay, no document.');

    // Another turn's words leave it waiting.
    t.askIfDocument(goal);
    final fromOther = runZoned(() => t.clarifyAnswer('yes'), zoneValues: {HaleyDocumentTools.turnKey: Object()});
    expect(fromOther, isNull);
    expect(t.clarifying, goal);
    // Expired: not answerable.
    now = now.add(const Duration(seconds: 61));
    expect(t.clarifyAnswer('yes'), isNull);
    expect(t.clarifying, isNull);

    // On Home: answerable only once the card showed it, and only in its own session.
    t.requireDelivery = true;
    t.askIfDocument(goal);
    expect(t.clarifyAnswer('yes'), isNull, reason: 'not shown yet');
    expect(t.clarifying, goal);
    final ack = t.deliveryAck!;
    expect(t.acknowledge('${HaleyDocumentTools.sessionGeneration + 1}:${ack.split(':').last}'), isFalse,
        reason: 'another session\'s ack');
    expect(t.acknowledge('${HaleyDocumentTools.sessionGeneration}:p0'), isFalse, reason: 'another prompt\'s ack');
    expect(t.acknowledge(ack), isTrue);
    expect(t.clarifyAnswer('yes')?.goal, goal);
  });

  test('a read-back is answerable on Home only after its own prompt token was acknowledged', () async {
    final t = HaleyDocumentTools(HaleyDocumentWorkspace(document: _doc, folder: _folder))..requireDelivery = true;
    expect(t.deliveryAck, isNull, reason: 'nothing waits');
    t.askIfDocument('make a list of ten birthday gift ideas');
    final first = t.deliveryAck!;
    t.clarifying = null;
    t.askIfDocument('create a story about a dragon');
    final second = t.deliveryAck!;
    expect(second, isNot(first), reason: 'each prompt has its own token');
    expect(t.acknowledge(first), isFalse, reason: 'an older prompt\'s ack never arms the newer one');
    HaleyDocumentTools.endSession();
    expect(t.acknowledge(second), isFalse, reason: 'the instance dropped nothing here, but the session moved on');
  });
}