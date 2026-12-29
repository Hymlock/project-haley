import 'dart:convert';
import 'package:private_agent/services/haley_exports.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_files_screen.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_filing.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory temp;
  late String folder;
  late bool locked;
  late List<String> writes;
  late HaleyJobQueue queue;
  late bool stop;
  late HaleyFiling filing;
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'jarvis_todos_v1': '[{"task":"walk","token":"forbidden"}]',
      'password': 'forbidden',
    });
    temp = await Directory.systemTemp.createTemp('exports');
    // Retain the real export route, but give each test private fixture
    // directories instead of reading the shared host library.
    filing = HaleyFiling(
      lib: HaleyLibrary(storageRoot: Directory(temp.path + '/shared')),
      sources: {},
    );
    HaleyExports.instanceForTest = HaleyExports(filing, documents: () async => temp);
    folder = temp.uri.pathSegments.where((s) => s.isNotEmpty).last;
    queue = HaleyJobQueue(temp);
    HaleyJobQueue.sharedForTest = queue;
    HaleyHeadlessTurn.cardUnlocked = true;
    locked = false;
    stop = false;
    writes = [];
    filing.sources
      ..clear()
      ..['history'] = () async => [
        for (final i in [1, 2])
          Made(
            'id$i',
            LibraryKind.documents,
            'txt',
            name: 'Test',
            bytes: () async => utf8.encode('note $i'),
          ),
      ];
    messenger.setMockMethodCallHandler(filing.channel, (call) async {
      if (call.method == 'access') return {'locked': locked, 'allFiles': true};
      if (call.method == 'chosenFolder') return folder;
      if (call.method == 'copyIn') {
        final from = call.arguments['from'] as String;
        expect(from, startsWith('code:'));
        final path = call.arguments['path'] as String;
        await File(temp.path + '/Code/' + from.substring(5)).copy(filing.lib.storageRoot.path + '/' + path);
        writes.add(path);
        if (stop) await queue.cancel(call.arguments['job'] as String);
        return null;
      }
      if (call.method == 'writeNew') {
        final path = call.arguments['path'] as String;
        final file = File('${filing.lib.storageRoot.path}/$path');
        await file.create(exclusive: true);
        await file.writeAsBytes(call.arguments['bytes'] as Uint8List);
        writes.add(path);
        if (stop) await queue.cancel(call.arguments['job'] as String);
        return null;
      }
      return null;
    });
  });
  tearDown(() async {
    HaleyExports.instanceForTest = null;
    messenger.setMockMethodCallHandler(filing.channel, null);
    HaleyJobQueue.sharedForTest = null;
    await temp.delete(recursive: true);
  });
  Future<String> spoken() async => (await answerSharedFile(
    FileRequest.parse('export everything')!,
    withoutScreen: true,
  )).spoken;
  test('spoken export preserves both names and contents', () async {
    expect(await spoken(), contains('Copied 2'));
    expect(writes.last, endsWith('Test (2).txt'));
    expect(
      [
        for (final path in writes)
          File('${filing.lib.storageRoot.path}/$path').readAsStringSync(),
      ],
      ['note 1', 'note 2'],
    );
  });
  test('direct slide and sensor saves reach export, unrelated or replaced files do not', () async {
    final lib = HaleyLibrary(storageRoot: temp);
    final own = HaleyFiling(lib:lib,sources:{});
    lib.settle = null;
    final slide = await lib.save(LibraryKind.documents,[1,2,3],'pptx',name:'Brief edited');
    await lib.save(LibraryKind.documents,[4,5],'csv',name:'Air',source:'sensor record');
    await File('${slide.file.parent.path}/Other.pptx').writeAsBytes([9]);
    final failed=<String>[];
    final rows = <ExportRow>[];
    await HaleyExports(own).addFiledDocuments(rows,failed);
    expect(failed,isEmpty);
    expect(rows.map((r)=>r.title),unorderedEquals(['Brief edited.pptx','Air.csv']));
    final saved = rows.singleWhere((r)=>r.title.endsWith('.pptx'));
    expect(await saved.item.bytes!(),[1,2,3]);
    await slide.file.writeAsBytes([3,2,1]);
    expect(await saved.item.bytes!(),isNull);
  });

  test('tracked Code folder follows a move while secret containers stay out', () async {
    final lib = HaleyLibrary(storageRoot: temp);
    final own = HaleyFiling(lib: lib, sources: {});
    lib.settle = null;
    final project = File('${temp.path}/Documents/Haley/Projects moved/.haley-meta/folder.json');
    await project.parent.create(recursive: true);
    await project.writeAsString('{"for":"code"}');
    expect(await HaleyExports(own).sharedCodeFolder(), 'Documents/Haley/Projects moved');
    for (final name in ['app/.env.local', 'app/id_ed25519', 'app/.git/config', 'app/keys/key.p12',
      'app/credentials.json', 'Passwords.kdbx', 'app/../other']) {
      expect(HaleyExports.codeMayExport(name), isFalse, reason: name);
    }
    for (final name in ['app/.gitignore', 'app/lib/main.dart', 'app/keybindings.json', 'app/assets/cover.png']) {
      expect(HaleyExports.codeMayExport(name), isTrue, reason: name);
    }
  });

  test('earlier move-only producers appear in Files catalog and export by copy', () async {
    final lib = HaleyLibrary(storageRoot: temp);
    final own = HaleyFiling(lib: lib);
    lib.settle = null;
    own.sources.removeWhere((key, _) => key != 'earlier');
    final source = File('${temp.path}/Pictures/Haley/Existing.png');
    await source.parent.create(recursive: true);
    await source.writeAsBytes([1, 2, 3]);
    messenger.setMockMethodCallHandler(own.channel, (call) async {
      if (call.method == 'access') return {'locked': false, 'allFiles': true};
      expect(call.method, 'copy');
      final from = call.arguments['path'] as String;
      expect(from, 'Pictures/Haley/Existing.png');
      final to = call.arguments['to'] as String;
      await File('${temp.path}/$from').copy('${temp.path}/$to');
      return to;
    });
    final e = HaleyExports(own);
    final failed = <String>[];
    final rows = await e.catalog(failed);
    expect(rows.single.item.move?.path.replaceAll('\\', '/'),
        source.path.replaceAll('\\', '/'));
    expect(failed, isEmpty);
    final to = await e.copy(rows.single, 'Exports');
    expect(await File('${temp.path}/$to').readAsBytes(), [1, 2, 3]);
    expect(await source.readAsBytes(), [1, 2, 3]);
    final other = await File('${temp.path}/unrelated.png').writeAsBytes([9]);
    await expectLater(e.copy((title: 'Unrelated', item: Made('wrong', LibraryKind.pictures,
      'png', name: 'Unrelated', move: other)), 'Exports'), throwsStateError);
  });

  test('locked', () async {
    locked = true;
    expect(await spoken(), contains('Unlock'));
    expect(writes, isEmpty);
  });
  for (final cancel in [false,true]) {
    test('private nested code keeps bytes and honors cancellation: $cancel', () async {
      filing.sources.clear();
      final dir = await Directory(temp.path + '/Code/project').create(recursive: true);
      for (final name in ['main.dart','other.dart','.haley-meta/private']) {
        await (await File(dir.path + '/' + name).create(recursive: true)).writeAsString('payload ' + name);
      }
      stop = cancel;
      final outcome = await HaleyExports(filing, documents: () async => temp).export();
      expect(writes, hasLength(cancel ? 1 : 2));
      if (cancel) expect(outcome, isNot(contains('Copied 2')));
      for (final path in writes) {
        expect(path, contains('/project/'));
        expect(path, isNot(contains('.haley-meta')));
        expect(await File(filing.lib.storageRoot.path + '/' + path).readAsString(), 'payload ' + path.split('/').last);
      }
    });
  }
  test('cancel after one', () async {
    stop = true;
    await spoken();
    expect(writes, hasLength(1));
  });
  test('a personal export approved for one folder writes nothing once the folder is another', () async {
    filing.sources['history'] = () async => [];
    final said = await HaleyExports.instance.export(
        confirmPersonal: () async => true, only: const {'To-dos'}, approvedFolder: 'Elsewhere/Exports/2026-12-18/Personal data');
    expect(said, HaleyExports.folderMoved);
    expect(writes, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 200));
  });

  test('the Files folder moving while the export reads writes only to the approved folder', () async {
    filing.sources['history'] = () async => [];
    await filing.lib.settle?.call(filing.lib);
    final approved = HaleyExports.personalFolder();
    final was = HaleyExports.wakeClips;
    HaleyExports.wakeClips = () async {
      filing.lib.base = 'Moved';
      return [];
    };
    addTearDown(() => HaleyExports.wakeClips = was);
    await HaleyExports.instance.export(confirmPersonal: () async => true, approvedFolder: approved);
    expect(writes, isNotEmpty);
    for (final w in writes) {
      expect(w, startsWith('$approved/'));
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  });

  test('export my memories copies only the asked groups: no others, no wake recordings (B26)', () async {
    filing.sources['history'] = () async => [];
    const voice = MethodChannel('com.local.haley/local_voice');
    messenger.setMockMethodCallHandler(voice, (call) async => switch (call.method) {
          'wakeClips' => [{'id': 'haley/r-5.clip', 'haley': true, 'real': true, 'at': 0}],
          'wakeClip' => Uint8List.fromList(utf8.encode('RIFF')),
          _ => null,
        });
    addTearDown(() => messenger.setMockMethodCallHandler(voice, null));
    await HaleyExports.instance.export(confirmPersonal: () async => true, only: const {'Memories'});
    expect(writes.where((w) => w.endsWith('.wav')), isEmpty);
    for (final w in writes) {
      expect(File('${filing.lib.storageRoot.path}/$w').readAsStringSync(), isNot(contains('walk')));
    }
    writes.clear();
    printOnFailure(await HaleyExports.instance.export(confirmPersonal: () async => true, only: const {'To-dos'}));
    expect(writes, isNotEmpty);
    expect(writes.where((w) => w.endsWith('.wav')), isEmpty);
    final text = File('${filing.lib.storageRoot.path}/${writes.single}').readAsStringSync();
    expect(text, allOf(contains('walk'), isNot(contains('forbidden'))));
    expect(HaleyExports.warningFor(const {'Memories'}), startsWith('This copies your memories out as readable files'));
    expect(HaleyExports.warning, allOf(contains('wake recordings'), contains('conversation history'), contains('not your encrypted backup'),
        contains('${filing.lib.base}/${HaleyLibrary.exports}/'), isNot(contains('<today>'))));
  });
  for (final yes in [false, true]) {
    testWidgets('personal export consent $yes', (tester) async {
      filing.sources['history'] = () async => [];
      const voice = MethodChannel('com.local.haley/local_voice');
      messenger.setMockMethodCallHandler(voice, (call) async => switch (call.method) {
            'wakeClips' => [{'id': 'haley/r-5.clip', 'haley': true, 'real': true, 'at': 0}],
            'wakeClip' => call.arguments == 'haley/r-5.clip' ? Uint8List.fromList(utf8.encode('RIFF')) : null,
            _ => null,
          });
      addTearDown(() => messenger.setMockMethodCallHandler(voice, null));
      await tester.pumpWidget(
        const MaterialApp(
          home: HaleyFilesScreen(initialPath: HaleyFiles.privatePlace),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Export encrypted data'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(HaleyExports.warning), findsOneWidget);
      expect(writes, isEmpty);
      await tester.tap(find.text(yes ? 'Confirm' : 'Cancel'));
      for (var i = 0; i < 600; i++) {
        await tester.pump(const Duration(milliseconds: 5));
        if (find.byType(SelectableText).evaluate().isNotEmpty) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 3)),
        );
      }
      expect(find.byType(SelectableText), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      Navigator.of(tester.element(find.byType(SelectableText))).pop();
      await tester.pumpAndSettle();
      if (yes) {
        expect(writes, hasLength(2));
        expect(writes.last, allOf(contains('/Personal data/Haley'), endsWith('.wav')));
        expect(File('${filing.lib.storageRoot.path}/${writes.last}').readAsStringSync(), 'RIFF');
        final raw = File(
          '${filing.lib.storageRoot.path}/${writes.first}',
        ).readAsStringSync();
        expect(raw, contains('walk'));
        expect(raw, isNot(contains('forbidden')));
      } else {
        expect(writes, isEmpty);
      }
      HaleyRuns.instance.resetForTest();
      await tester.pump(const Duration(seconds: 31));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump(const Duration(milliseconds: 5));
      }
    });
  }
}
