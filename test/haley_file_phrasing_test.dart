import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Owner, Dec 19: full voice control of files, however it is asked.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('content replies distinguish actual matches from incomplete coverage', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('haley-content-check');
    HaleyJobQueue.sharedForTest = HaleyJobQueue(dir);
    addTearDown(() async {
      HaleyJobQueue.sharedForTest = null;
      try { await dir.delete(recursive: true); } on FileSystemException { /* Windows may hold the queue. */ }
    });
    final req = FileRequest.parse('find a file with the words blue heron inside it')!;
    expect(req.contents, isTrue);
    expect(req.query, 'blue heron');
    final files = HaleyFiles();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var matches = <Map<String, Object>>[];
    var incomplete = true;
    messenger.setMockMethodCallHandler(files.channel, (call) async {
      expect(call.method, 'search');
      expect(call.arguments['contents'], isTrue);
      return {'matches': matches, 'incomplete': incomplete};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(files.channel, null));
    final actions = HaleyFileActions(files);
    final empty = await actions.readFound(req);
    expect(empty.spoken, contains('could not be fully searched'));
    expect(empty.found, isNull);
    matches = [{'path': 'Download/synthetic-results.docx', 'name': 'synthetic-results.docx'}];
    final partial = await actions.readFound(req);
    expect(partial.spoken, allOf(contains('with blue heron inside'), contains('could not be fully searched')));
    expect(partial.found, isNull);
    expect(partial.complete, isFalse);
    incomplete = false;
    final whole = await actions.readFound(req);
    expect(whole.found, 'Download/synthetic-results.docx');
    expect(whole.complete, isTrue);
  });

  test('Downloads listing uses adjacent local calendar weeks without overlap', () async {
    final files = HaleyFiles();
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - (now.weekday - DateTime.monday));
    final ms = monday.millisecondsSinceEpoch;
    Map<String, Object> row(String name, int modified) =>
        {'path': 'Download/$name', 'name': name, 'modified': modified};
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(files.channel, (call) async {
      expect(call.method, 'list');
      return [
        row('last-item', ms - 1),
        row('boundary-item', ms),
        row('outside-item', DateTime(monday.year, monday.month, monday.day - 7).millisecondsSinceEpoch - 1),
      ];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(files.channel, null));
    final actions = HaleyFileActions(files);
    final last = await actions.read(FileRequest.parse('show downloads last week')!);
    final current = await actions.read(FileRequest.parse('show downloads this week')!);
    expect(last, allOf(contains('last-item'), isNot(contains('boundary-item')), isNot(contains('outside-item'))));
    expect(current, allOf(contains('boundary-item'), isNot(contains('last-item')), isNot(contains('outside-item'))));
  });

  test('Downloads by day, in many wordings', () {
    for (final (said, day) in [
      ('what files did I download today', 'today'),
      ('what did I download today', 'today'),
      ('Haley, what did I download yesterday?', 'yesterday'),
      ('can you show me the files I downloaded today please', 'today'),
      ("show me yesterday's downloads", 'yesterday'),
      ('list my downloads from this week', 'this-week'),
      ('show downloads last week', 'last-week'),
      ('show downloads this week', 'this-week'),
      ('what did I download in the last week', 'week'),
      ('any new downloads today', 'today'),
      ('did I download anything yesterday', 'yesterday'),
      ('which files were downloaded today', 'today'),
    ]) {
      final r = FileRequest.parse(said);
      expect(r?.op, 'search', reason: said);
      expect(r?.query, day, reason: said);
      expect(r?.path, 'Download', reason: said);
    }
  });

  test('a literal payload keeps its own ending', () {
    expect(FileRequest.plainAsk('create a file called note that says please wait for me'),
        'create a file called note that says please wait for me');
    expect(FileRequest.plainAsk('Haley, can you list my downloads for me please?'), 'list my downloads');
    expect(FileRequest.parse('Haley, please make a file called note that says Please wait for me!')?.query,
        'Please wait for me!');
    expect(FileRequest.parse('show files from last week')?.query, 'last-week');
  });

  test('a named archive listed, however it is asked (owner, Dec 19)', () {
    for (final said in [
      "what's in haley-fixture-pair.zip",
      'whats in haley-fixture-pair.zip',
      'what is in haley-fixture-pair.zip',
      'list the files in haley-fixture-pair.zip',
      'show me what is inside the haley-fixture-pair.zip file',
      'what does haley-fixture-pair.zip contain',
      'which files are in haley-fixture-pair.zip',
      'list the contents of haley-fixture-pair.zip',
    ]) {
      final r = FileRequest.parse(said);
      expect(r?.op, 'archive', reason: said);
      expect(r?.path, 'haley-fixture-pair.zip', reason: said);
      expect(matchOpenDocumentFind(said), isNull, reason: said);
    }
    expect(FileRequest.parse('unzip haley-fixture-pair.zip')?.op, 'unzip');
  });

  test('a folder listed, in many wordings', () {
    for (final said in [
      "what's in my downloads folder",
      'what is in my downloads',
      'find out what is in the downloads',
      'Haley, can you check what is in my downloads folder?',
      'list my downloads',
      'look in my downloads folder',
      'tell me what is in my downloads',
      'what do I have in my downloads',
    ]) {
      final r = FileRequest.parse(said);
      expect(r?.op, 'list', reason: said);
      expect(r?.path, contains('Download'), reason: said);
    }
  });

  test('unrelated requests stay unrelated', () {
    for (final said in ['what is in the news today', 'download the pdf from irs.gov', 'what did I eat yesterday']) {
      expect(FileRequest.parse(said)?.op, isNot(anyOf('search', 'list')), reason: said);
    }
  });
}
