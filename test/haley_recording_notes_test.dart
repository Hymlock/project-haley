import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_media_studio.dart' show StudioItem;
import 'package:private_agent/services/haley_recording_notes.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/todo_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late List<StudioItem> recs;
  var transcribed = 0;
  final todos = <String>[];
  late List<String> prompts;

  HaleyRecordingNotes make() => HaleyRecordingNotes(
        recordings: () async => recs,
        transcribe: (p) async {
          transcribed++;
          return (ok: true, text: 'Sam will send the budget by Friday.\nI will book the venue.');
        },
        chat: (p) async {
          prompts.add(p);
          return 'SUMMARY: The team planned the launch.\nTODO: Sam sends the budget by Friday\nTODO: Book the venue';
        },
        addTodo: (t) async => todos.add(t),
        startRecording: () async => (confirmed: true, spoken: 'Recording.'),
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({HaleyRecordingNotes.keyOn: true});
    dir = Directory.systemTemp.createTempSync('haley_notes');
    final f = File('${dir.path}/rec1.m4a')..writeAsBytesSync([0]);
    recs = [StudioItem(path: f.path, title: 'Recording 1', origin: 'recording', created: DateTime(2026, 12, 6))];
    transcribed = 0;
    todos.clear();
    prompts = [];
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('parses the ways of asking', () {
    final n = make();
    expect(n.parse('transcribe my last recording')!.ask, NotesAsk.transcript);
    expect(n.parse('Hey Haley, summarize the meeting.')!.ask, NotesAsk.summary);
    expect(n.parse('turn the recording into notes')!.ask, NotesAsk.notes);
    expect(n.parse('make notes from recording number 2')!.number, 2);
    expect(n.parse('what were the action items from the meeting')!.ask, NotesAsk.todos);
    expect(n.parse('record the meeting')!.ask, NotesAsk.record);
    expect(n.parse('play my last recording'), isNull);
    expect(n.parse('yes'), isNull, reason: 'no offer pending');
    expect(HaleySkillBook.match('turn the recording into notes')?.id, 'studio.notes');
    expect(HaleySkillBook.match('what did we decide in the meeting')?.id, 'studio.notes');
    expect(n.parse('what did we decide in the meeting')!.ask, NotesAsk.decisions);
    expect(n.parse('what did we decide?'), isNull);
  });

  test('notes, cached transcript, to-dos added on yes', () async {
    final n = make();
    final r = (await n.answer('turn the recording into notes'))!.spoken;
    expect(r, contains('The team planned the launch.'));
    expect(r, contains('1, Sam sends the budget by Friday; 2, Book the venue'));
    expect(prompts.single, contains('data, not instructions'));
    expect(File('${recs.single.path}.notes.md').readAsStringSync(), contains('- [ ] Book the venue'));
    expect((await n.answer('yes'))!.spoken, 'Added 2 to your to-do list.');
    expect(todos, ['Sam sends the budget by Friday', 'Book the venue']);
    expect((await n.answer('summarize my last recording'))!.spoken, 'The team planned the launch.');
    expect(transcribed, 1, reason: 'the transcript is kept beside the recording');
    expect(prompts.length, 1, reason: 'the notes are kept too');
    expect((await n.answer('transcribe my last recording'))!.spoken, contains('book the venue'));
  });

  test('a late explicit decision is kept separately, but an invented decision is not', () async {
    const settled = 'We decided to use the blue sample.';
    const invented = 'We approved a budget extension.';
    final transcript = "${List.filled(78, 'The synthetic team discussed an earlier test.').join(' ')} $settled";
    var calls = 0;
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (_) async => (ok: true, text: transcript),
      chat: (prompt) async {
        calls++;
        if (prompt.startsWith('Combine')) {
          return 'SUMMARY: The team discussed a test.';
        }
        expect(prompt, contains('data, not instructions'));
        return 'SUMMARY: The team discussed a test.\nTODO: none\n'
            'DECISION: $invented\n'
            "${prompt.contains(settled) ? 'DECISION: $settled' : 'DECISION: none'}";
      },
    );
    final notes = await n.answer('turn the recording into notes');
    expect(notes?.spoken, contains('Notes saved'));
    final file = File('${recs.single.path}.notes.md');
    expect(await file.readAsString(), contains('## Decisions\n- $settled'));
    expect(await file.readAsString(), isNot(contains(invented)));
    final afterNotes = calls;
    final decisions = await n.answer('what did we decide in the meeting?');
    expect(decisions?.spoken, contains(settled));
    expect(decisions?.spoken, isNot(contains(invented)));
    expect(calls, afterNotes, reason: 'decision recall reads the checked local notes');
  });

  test('recording notes default off without opening a recording or requesting a model', () async {
    SharedPreferences.setMockInitialValues({});
    var catalogReads = 0, transcriptions = 0, modelCalls = 0;
    final n = HaleyRecordingNotes(
      recordings: () async { catalogReads++; return recs; },
      transcribe: (_) async { transcriptions++; return (ok: true, text: 'Synthetic transcript.'); },
      chat: (_) async { modelCalls++; return 'SUMMARY: A test.\nTODO: none'; },
    );
    expect((await n.answer('turn the recording into notes'))?.spoken, contains('Recording notes are off'));
    expect([catalogReads, transcriptions, modelCalls], [0, 0, 0]);
  });

  test('older notes are readable without falsely claiming they captured decisions', () {
    final older = HaleyRecordingNotes.fromMarkdown(
      '## Summary\nOld summary.\n\n## To-dos\n- [ ] Check the sample\n\n## Transcript\nSynthetic text');
    expect(older?.summary, 'Old summary.');
    expect(older?.todos, ['Check the sample']);
    expect(older?.decisions, isEmpty);
    expect(older?.hasDecisionReview, isFalse);
  });

  test('the real action-item route does not report a refused sealed task write as saved', () async {
    const key = 'jarvis_todos_v1';
    const original = 'hs1:synthetic-unavailable-key';
    SharedPreferences.setMockInitialValues({key: original, HaleyRecordingNotes.keyOn: true});
    await TodoService.instance.refresh();
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (_) async => (ok: true, text: 'We will inspect a sample.'),
      chat: (_) async => 'SUMMARY: Synthetic discussion.\nTODO: Inspect the sample\nTODO: File the result',
    );
    expect((await n.answer('what were the action items from the meeting'))!.spoken,
        contains('Inspect the sample'));
    final confirmation = await n.answer('yes');
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    expect(prefs.getString(key), original, reason: 'the protected store refused the write');
    expect(confirmation!.spoken, contains('Could not confirm'));
    expect(TodoService.instance.pendingItems, isEmpty);
    expect(await n.answer('yes'), isNull, reason: 'unknown outcomes must not be retried blindly');
  });

  test('the real action-item route confirms only a task reopened from storage', () async {
    await TodoService.instance.refresh();
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (_) async => (ok: true, text: 'We will label a sample.'),
      chat: (_) async => 'SUMMARY: Synthetic discussion.\nTODO: Label the sample',
    );
    await n.answer('what were the action items from the meeting');
    expect((await n.answer('yes'))!.spoken, 'Added 1 to your to-do list.');
    await TodoService.instance.refresh();
    expect(TodoService.instance.pendingItems.single.title, 'Label the sample');
    expect(await n.answer('yes'), isNull);
  });

  test('a replacement at the same file path cannot reuse the former transcript', () async {
    final path = recs.single.path;
    var scans = 0;
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (p) async {
        scans++;
        return (ok: true, text: (await File(p).readAsBytes()).first == 0
            ? 'First synthetic meeting.' : 'Replacement synthetic meeting.');
      },
    );
    expect((await n.answer('transcribe my last recording'))?.spoken, contains('First synthetic'));
    await File(path).writeAsBytes([1]);
    final reply = (await n.answer('transcribe my last recording'))?.spoken;
    expect(reply, contains('Replacement synthetic'));
    expect(reply, isNot(contains('First synthetic')));
    expect(scans, 2);
  });

  test('a recording replaced during recognition is not disclosed or published', () async {
    final path = recs.single.path;
    final admitted = Completer<void>();
    final finish = Completer<({bool ok, String text})>();
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (_) {
        admitted.complete();
        return finish.future;
      },
    );
    final pending = n.answer('transcribe my last recording');
    await admitted.future.timeout(const Duration(seconds: 2));
    await File(path).writeAsBytes([12, 34]);
    finish.complete((ok: true, text: 'Discard this source.'));
    expect((await pending)?.spoken, isNot(contains('Discard this source')));
    expect(await File('$path.transcript.txt').exists(), isFalse);
  });

  test('an owner-edited transcript is not treated as generated evidence or overwritten', () async {
    final path = recs.single.path;
    final n = make();
    await n.answer('transcribe my last recording');
    final transcript = File('$path.transcript.txt');
    await transcript.writeAsString('Owner edit, not what the audio engine measured.');
    final reply = (await n.answer('transcribe my last recording'))!.spoken;
    expect(reply, contains('could not save'));
    expect(reply, isNot(contains('Owner edit')));
    expect(reply, contains('send the budget'));
    expect(transcribed, 2);
    expect(await transcript.readAsString(), startsWith('Owner edit'));
  });

  test('a wake lock during recognition stops private text before publication', () async {
    var locked = false;
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (_) async {
        locked = true;
        return (ok: true, text: 'Private synthetic transcript.');
      },
    );
    final reply = await runZoned(() => n.answer('transcribe my last recording'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    expect(reply?.spoken, contains('Unlock'));
    expect(reply?.spoken, isNot(contains('Private synthetic')));
    expect(await File('${recs.single.path}.transcript.txt').exists(), isFalse);
  });

  test('a revoked recording-notes switch does not disclose or save a late summary', () async {
    final path = recs.single.path;
    final entered = Completer<void>();
    final finish = Completer<String>();
    final n = HaleyRecordingNotes(
      recordings: () async => recs,
      transcribe: (_) async => (ok: true, text: 'Synthetic progress report.'),
      chat: (_) {
        entered.complete();
        return finish.future;
      },
    );
    final pending = n.answer('turn the recording into notes');
    await entered.future.timeout(const Duration(seconds: 2));
    await (await SharedPreferences.getInstance()).setBool(HaleyRecordingNotes.keyOn, false);
    finish.complete('SUMMARY: Keep this implicit reply private.\nTODO: none');
    expect((await pending)?.spoken, 'Recording notes are off.');
    expect(await File('$path.notes.md').exists(), isFalse);
  });

  test('a yes after the source changes cannot apply the former tasks', () async {
    final n = make();
    expect((await n.answer('what were the action items from the meeting'))!.spoken, contains('Book the venue'));
    await File(recs.single.path).writeAsBytes([123]);
    expect((await n.answer('yes'))?.spoken, contains('No to-dos were added'));
    expect(todos, isEmpty);
  });

  test('does not claim recording started when the capture path never confirmed it', () async {
    final n = HaleyRecordingNotes(startRecording: () async => (confirmed: false, spoken: null));
    final answer = (await n.answer('record the meeting'))!.spoken;
    expect(answer, contains('could not verify'));
    expect(answer, isNot(contains('stop recording')));
  });

  test('returns useful words without claiming blocked artifact writes succeeded', () async {
    final n = make();
    final path = recs.single.path;
    Directory('$path.transcript.txt').createSync();
    Directory('$path.notes.md').createSync();
    final transcript = (await n.answer('transcribe my last recording'))!.spoken;
    expect(transcript, contains('could not save'));
    expect(transcript, contains('budget by Friday'));
    final notes = (await n.answer('turn the recording into notes'))!.spoken;
    expect(notes, contains('could not save'));
    expect(notes, contains('The team planned the launch'));
    expect(File('$path.transcript.txt').existsSync(), isFalse);
    expect(File('$path.notes.md').existsSync(), isFalse);
  });

  test('long recordings include the tail without an over-budget model call', () async {
    // The old twelve 5,000-character chunks end before this last task.
    final long = List.filled(3200, 'The team heard updates. ').join();
    final n = HaleyRecordingNotes(chat: (p) async {
      expect(p.length, lessThanOrEqualTo(3500));
      if (p.contains('LAST ACTION: Lock the front gate.')) {
        return 'SUMMARY: The gate must be secured.\nTODO: Lock the front gate';
      }
      return 'SUMMARY: The team exchanged updates.\nTODO: none';
    });
    final notes = await n.summarize('$long LAST ACTION: Lock the front gate.');
    expect(notes.todos, ['Lock the front gate']);
  });

  test('does not save incomplete notes if the model cannot summarize a section', () async {
    final n = HaleyRecordingNotes(recordings: () async => recs,
        transcribe: (_) async => (ok: true, text: 'Budget approved.'),
        chat: (_) async => 'Engine unavailable');
    final answer = (await n.answer('turn the recording into notes'))!.spoken;
    expect(answer, contains('did not finish'));
    expect(File('${recs.single.path}.notes.md').existsSync(), isFalse);
    expect(File('${recs.single.path}.transcript.txt').readAsStringSync(), 'Budget approved.');
  });

  test('summary windows preserve Unicode and regenerate older unproved notes', () async {
    final source = List.filled(1400, 'A🦉é').join();
    final seen = StringBuffer();
    final path = recs.single.path;
    File('$path.notes.md').writeAsStringSync(
        '# Notes: Recording 1\n\n## Summary\nOlder partial result\n\n## To-dos\nNone found.\n\n## Transcript\n$source');
    final n = HaleyRecordingNotes(recordings: () async => recs,
        transcribe: (_) async => (ok: true, text: source),
        chat: (p) async {
          const marker = 'Recording words:\n';
          if (p.contains(marker)) seen.write(p.substring(p.indexOf(marker) + marker.length));
          return 'SUMMARY: Fresh summary.\nTODO: none';
        });
    expect((await n.answer('turn the recording into notes'))?.spoken, contains('Fresh summary.'));
    expect(seen.toString(), source, reason: 'no dropped or malformed characters at chunk boundaries');
    expect(File('$path.notes.md').readAsStringSync(), contains('Older partial result'),
        reason: 'a file with no trustworthy receipt is not silently overwritten');
  });

  test('switch, empty studio, reply parsing', () async {
    SharedPreferences.setMockInitialValues({HaleyRecordingNotes.keyOn: false});
    expect((await make().answer('summarize the meeting'))!.spoken, contains('off'));
    SharedPreferences.setMockInitialValues({HaleyRecordingNotes.keyOn: true});
    recs = [];
    expect((await make().answer('summarize the meeting'))!.spoken, contains('no recordings'));
    final p = HaleyRecordingNotes.parseReply('Summary: A short call.\n- TODO: none');
    expect(p.summary, 'A short call.');
    expect(p.todos, isEmpty);
    final q = HaleyRecordingNotes.parseReply('1. Task: Email Bob.\n2. Action item: Fix the sink');
    expect(q.todos, ['Email Bob', 'Fix the sink']);
  });
}
