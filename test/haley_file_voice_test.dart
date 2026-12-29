import 'dart:io';
import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_file_actions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FileRequest? p(String s) => FileRequest.parse(s);

  test('general file verbs parse to direct requests', () {
    expect(p('list my DCIM folder')!.op, 'list');
    expect(p('what is in my downloads')!.path, 'Download');
    expect(p('search my files for invoice')!.query, 'invoice');
    expect(p('where is report.pdf')!.query, 'report.pdf');
    final rename = p('rename report.pdf to taxes')!;
    expect([rename.op, rename.path, rename.to, rename.named], ['rename', 'report.pdf', 'taxes', true]);
    final move = p('move report.pdf to Documents')!;
    expect([move.op, move.path, move.to], ['move', 'report.pdf', 'Documents']);
    expect(p('make a folder called Taxes in Documents')!.path, 'Documents/Taxes');
    expect(p('delete report.pdf')!.op, 'trash');
    expect(p('put report.pdf in the trash')!.op, 'trash');
    expect(p('restore report.pdf')!.op, 'restore');
    expect(p('open report.pdf')!.op, 'open');
    expect(p('share that file'), isNull, reason: 'no file was just named');
    HaleyFileActions.instance.lastFile = 'Download/report.pdf';
    expect(p('share that file')!.path, 'that file');
    HaleyFileActions.instance.lastFile = null;
    HaleyFileActions.instance.lastFileAt = DateTime(2000);
    expect(p('show properties for report.pdf')!.op, 'stat');
    expect(p('find big files')!.sort, 'big');
    expect(p('find files from yesterday')!.sort, 'recent');
    // Speech: "report pdf", "report dot pdf" (the panel drops dots).
    expect(p('rename report pdf to taxes')!.path, 'report.pdf');
    expect(p('delete notes dot txt')!.path, 'notes.txt');
    expect(p('delete report.pdf in Downloads')!.path, 'report.pdf in Downloads');
    expect(p('find the pdf about taxes')!.op, 'search');
    expect(p('what is taking up space')!.op, 'space');
    expect(p("what's using my storage")!.op, 'space');
    expect(p('where did my storage go')!.op, 'space');
    expect(p('clean up my storage'), isNull, reason: 'library cleanup');
    expect(p('how much space is haley using'), isNull);
  });

  test('made things and ordinary words stay with their own tools', () {
    expect(p('delete that song'), isNull);
    expect(p('play my last song'), isNull);
    expect(p('open the studio'), isNull);
    expect(p('move the card to the left'), isNull);
    expect(p('share my location'), isNull);
    expect(p('rename it to Morning idea'), isNull);
    expect(p('move this file to archive'), isNull);
  });

  test('read-backs are plain words without paths', () {
    expect(HaleyFileActions.readBack([(op: 'rename', path: 'Download/report.pdf', to: 'Download/taxes.pdf')]),
        'Rename report.pdf to taxes.pdf, in Download?');
    expect(HaleyFileActions.readBack([(op: 'move', path: 'Download/a.pdf', to: 'Documents/a.pdf')]),
        'Move a.pdf from Download to Documents?');
    expect(HaleyFileActions.readBack([(op: 'trash', path: 'Download/notes.txt', to: null)]),
        'Put notes.txt from Download in the trash? You can bring it back.');
  });

  test('restore by name finds what went to the trash', () async {
    SharedPreferences.setMockInitialValues({});
    final api = HaleyFiles();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(api.channel, (c) async {
      return c.method == 'trash' ? 'Documents/Haley/.trash/abc' : null;
    });
    await api.execute('trash', 'Download/notes.txt', confirmed: true);
    final r = await HaleyFileActions(api).resolve(FileRequest.parse('restore notes.txt')!);
    expect([r.op, r.path, r.to], ['restore', 'Documents/Haley/.trash/abc', 'Download/notes.txt']);
    expect(HaleyFileActions.readBack([(op: r.op, path: r.path, to: r.to)]), 'Bring back notes.txt to Download?');
    await api.execute('restore', r.path, confirmed: true);
    expect(await HaleyFiles.trashed(), isEmpty);
  });

  test('a declined or expired file change keeps the file the owner last named', () async {
    final actions = HaleyFileActions.instance;
    final api = actions.files;
    actions.lastFile = 'Download/report.pdf';
    final r = await actions.resolve(FileRequest.parse('rename that file to taxes')!);
    expect(r.to, 'Download/taxes.pdf');
    expect(actions.lastFile, 'Download/report.pdf', reason: 'nothing changed yet');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(api.channel, (c) async => null);
    await actions.confirmed([(op: r.op, path: r.path, to: r.to)]);
    expect(actions.lastFile, 'Download/taxes.pdf');
    actions.lastFile = null;
    actions.lastFileAt = DateTime(2000);
  });

  test('storage breakdown keeps known, zero, unknown-size, missing and unreadable apart', () async {
    final api = HaleyFiles();
    final dir = await Directory.systemTemp.createTemp('haley-space');
    HaleyJobQueue.sharedForTest = HaleyJobQueue(dir);
    addTearDown(() async { HaleyJobQueue.sharedForTest = null; try { await dir.delete(recursive: true); } on FileSystemException { /* the queue lock may still be held */ } });
    Future<String> run(Map<String, Object?> sizes) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(api.channel, (c) async {
        final path = (c.arguments as Map)['path'];
        if (c.method == 'stat') {
          if (!sizes.containsKey(path)) throw PlatformException(code: 'files', message: 'Missing: $path');
          if (sizes[path] == 'nostat') throw PlatformException(code: 'files', message: 'Permission denied');
          return {'directory': true};
        }
        if (c.method == 'storage') {
          final v = sizes[path];
          if (v == 'locked') throw PlatformException(code: 'files', message: 'denied');
          return v;
        }
        return null;
      });
      return HaleyFileActions(api).read(const FileRequest('space', ''));
    }
    final mixed = await run({
      'DCIM': {'bytes': 5 << 20, 'unknown': 0, 'skipped': 0},
      'Download': {'bytes': 0, 'unknown': 0, 'skipped': 0},
      'Pictures': {'bytes': 1 << 20, 'unknown': 2, 'skipped': 0},
      'Music': 'locked',
      'Movies': 'nostat',
    });
    expect(mixed, startsWith('Largest shared folders I could measure: DCIM 5'));
    expect(mixed, contains('Pictures 1'));
    expect(mixed, isNot(contains('Download')));
    expect(mixed, contains('at least'));
    expect(mixed, contains('I could not read Movies and Music.'));
    expect(mixed, contains("Android's Storage settings"));
    expect(await run({'Download': {'bytes': 0, 'unknown': 0, 'skipped': 0}}), startsWith('Your shared folders I could read are empty.'));
    expect(await run({'Download': {'bytes': 0, 'unknown': 3, 'skipped': 0}}), startsWith('I could not count the sizes'));
    expect(await run({'DCIM': 'nostat'}), startsWith('I could not read your shared folders'));
    expect(await run({}), startsWith('I could not see your shared folders'));
    expect(await HaleyFileActions(api).read(const FileRequest('storage', 'Pictures')).then((_) => 'x').catchError((_) => 'x'), 'x');
    expect(HaleyFileActions.measured(7), (bytes: 7, partial: false));
    expect(HaleyFileActions.measured({'bytes': 7, 'unknown': 0, 'skipped': 1}), (bytes: 7, partial: true));
  });

  test('a misheard file name is asked about, never acted on by itself (owner, Dec 9)', () async {
    SharedPreferences.setMockInitialValues({});
    final api = HaleyFiles();
    final dir = await Directory.systemTemp.createTemp('haley-names');
    HaleyJobQueue.sharedForTest = HaleyJobQueue(dir);
    addTearDown(() async { HaleyJobQueue.sharedForTest = null; try { await dir.delete(recursive: true); } on FileSystemException { /* lock */ } });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(api.channel, (c) async {
      if (c.method != 'search') return null;
      final q = '${(c.arguments as Map)['query']}';
      return q == 'budjet' ? [{'name': 'budget sheet.xlsx', 'path': 'Download/budget sheet.xlsx'}] : <Object?>[];
    });

    try {
      await HaleyFileActions(api).resolve(const FileRequest('open', 'budjet sheet', named: true));
      fail('a file was picked by guess');
    } on FileNameNotFound catch (e) {
      expect(e.name, 'budjet sheet');
      expect(e.close, ['budget sheet.xlsx']);
    }
  });
}
