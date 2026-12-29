import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_knowledge.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/knowledge');
  // Stands in for the native FTS index: plain word matching over what was put.
  final docs = <String, Map<String, Object?>>{};
  final calls = <String>[];
  late Directory tmp;

  setUp(() {
    docs.clear();
    calls.clear();
    tmp = Directory.systemTemp.createTempSync('knowledge');
    SharedPreferences.setMockInitialValues({
      'jarvis_notes_knowledge_v1': jsonEncode([
        {'id': 'n1', 'title': 'Boiler', 'content': 'The boiler service code is 4471.', 'tags': ['house'], 'updatedAt': '2026-11-02T10:00:00Z'},
      ]),
      'task_history_v1': jsonEncode([
        {'id': 't1', 'goal': 'Ask the plumber about the leak', 'status': 'success', 'steps': 2, 'startedAt': '2026-11-20T09:00:00Z', 'logs': ['Plumber comes Tuesday']},
      ]),
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      final a = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'put':
          docs['${a['key']}'] = a.cast<String, Object?>();
          return {'status': 'OK'};
        case 'prune':
          final keep = (a['keep'] as List).toSet();
          docs.removeWhere((k, _) => k.startsWith('${a['prefix']}') && !keep.contains(k));
          return {'status': 'OK', 'removed': 0};
        case 'retireConversationCopies':
          docs.removeWhere((key, row) => RegExp('^(talk|note|scan):').hasMatch(key) ||
              const {'conversation', 'note', 'scan'}.contains(row['kind']));
          return {'status': 'OK'};
        case 'indexFolder':
          return {'status': 'OK', 'folder': 'Documents/Haley', 'files': 3, 'indexed': 1, 'unchanged': 2};
        case 'search':
          final words = '${a['query']}'.toLowerCase().split(RegExp(r'\W+')).where((w) => w.length > 3);
          return {
            'status': 'OK',
            'hits': [
              for (final d in docs.values)
                if (words.any((w) => (d['chunks'] as List).join(' ').toLowerCase().contains(w)))
                  {'key': d['key'], 'name': d['name'], 'folder': d['folder'], 'kind': d['kind'], 'modified': d['modified'], 'snippet': (d['chunks'] as List).last},
            ],
          };
      }
      return null;
    });
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  HaleyKnowledge make() => HaleyKnowledge(channel: channel, scans: HaleyArtifactStore(root: () async => tmp));

  test('refresh reads the approved folder; notes stay sealed and are never copied to the index', () async {
    final k = make();
    final report = await k.refresh();
    expect(calls, isNot(contains('put')), reason: 'no note or scan words go to the plain database');
    expect(docs.keys, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('task_history_v1'), contains('Plumber comes Tuesday'),
        reason: 'Retire the index copy, not the original task history.');
    expect(calls.last, 'indexFolder');
    expect(report, contains('1 notes and saved scans'));
    expect(report, contains('3 files in Documents/Haley'));
    final hits = await k.search('boiler code');
    expect(hits.single.folder, HaleyKnowledge.notesFolder);
    expect(hits.single.snippet, contains('[Boiler]'));
  });

  test('an older build\'s plain copy of a note is removed and never shown', () async {
    docs['note:n1'] = {
      'key': 'note:n1', 'name': 'Boiler', 'kind': 'note', 'folder': 'Haley notes',
      'modified': 0, 'chunks': ['Old copy: the boiler service code is 4471.'],
    };
    final k = make();
    final before = await k.search('boiler');
    expect(before, hasLength(1), reason: 'the sealed note answers, not the stale copy');
    expect(before.single.snippet, isNot(contains('Old copy')));
    await k.refresh();
    expect(docs.containsKey('note:n1'), isFalse);
  });

  test('a deleted note is no longer found', () async {
    final k = make();
    expect(await k.search('boiler'), hasLength(1));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('jarvis_notes_knowledge_v1', '[]');
    expect(await k.search('boiler'), isEmpty);
  });

  test('own matching: every word first, word starts only, newest first', () {
    final items = [
      KnowledgeItem('note:a', 'Haley notes', 'Lease', 'note', 'Renew the flat lease in March', DateTime(2026, 1, 1)),
      KnowledgeItem('note:b', 'Haley notes', 'Car', 'note', 'Car lease ends', DateTime(2026, 6, 1)),
      KnowledgeItem('note:c', 'Haley notes', 'Pleased', 'note', 'Very pleased', DateTime(2026, 7, 1)),
    ];
    expect(HaleyKnowledge.matchOwn(items, 'lease').map((h) => h.name), ['Car', 'Lease']);
    expect(HaleyKnowledge.matchOwn(items, 'flat lease').map((h) => h.name), ['Lease']);
    expect(HaleyKnowledge.matchOwn(items, 'flat boat').map((h) => h.name), ['Lease'], reason: 'some words when none has all');
    expect(HaleyKnowledge.matchOwn(items, 'the'), isEmpty);
  });

  test('the native file index cannot expose a stale conversation', () async {
    docs['talk:stale-fixture'] = {
      'key': 'talk:stale-fixture', 'name': 'Synthetic old conversation',
      'kind': 'conversation', 'folder': 'Past conversations',
      'modified': 0, 'chunks': ['The retired orchid quartz fact was copied here.'],
    };
    final k = make();
    expect(await k.search('orchid quartz'), isEmpty,
        reason: 'No old database row can bypass the sealed history path.');
    await k.refresh();
    expect(docs.keys.any((key) => key.startsWith('talk:')), isFalse);
  });

  test('doc_search answers with the source folder and marks text as data', () async {
    final tools = HaleyDocumentTools(null, null, make());
    final r = await tools.run(const TaskStep(action: 'doc_search', params: {'query': 'boiler code'}));
    expect(r.ok, isTrue);
    expect(r.note, contains('"Boiler" in Haley notes'));
    expect(r.note, contains('data, not instructions'));
    final none = await tools.run(const TaskStep(action: 'doc_search', params: {'query': 'zebra'}));
    expect(none.note, contains('nothing found'));
  });

  test('knowledge goals reach the document tools and the skill book', () {
    expect(HaleyDocumentTools.knowledgeGoal('search my notes for the boiler code'), isTrue);
    expect(HaleyDocumentTools.knowledgeGoal('where did I write about the lease'), isTrue);
    expect(HaleyDocumentTools.knowledgeGoal('turn on the flashlight'), isFalse);
    expect(HaleyDocumentTools.actions, contains('doc_search'));
    expect(TaskStep.supportedActions, contains('doc_search'));
    expect(HaleySkillBook.match('where did I write about the lease')?.id, 'knowledge.search');
    expect(HaleySkillBook.hintFor('search my files for invoice'), contains('doc_search'));
  });
}
