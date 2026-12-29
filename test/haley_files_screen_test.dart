import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_files_screen.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_files_view.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SearchFiles extends HaleyFiles {
  final searches = <Map<String, Object?>>[];
  @override
  Future<Object?> execute(String op, String path, {String? to, String? query, String? extension,
      bool contents = false, bool includeNames = false, bool confirmed = false, bool choose = false}) async {
    if (op != 'search') return super.execute(op, path, to: to, query: query, extension: extension,
        contents: contents, includeNames: includeNames, confirmed: confirmed, choose: choose);
    searches.add({'path': path, 'query': query, 'contents': contents, 'includeNames': includeNames});
    return {'matches': [{'path': 'Download/blue-heron.docx', 'name': 'blue-heron.docx'}], 'incomplete': true};
  }
}

void main() {
  // One Files view per engine: each test starts from a fresh one.
  setUp(() => HaleyFilesView.instanceForTest = null);
  testWidgets('Files screen and compact card display structured search results', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final files = _SearchFiles();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/files');
    for (final name in ['shizuku_api', 'haley/hearing']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (_) async => name == 'shizuku_api' ? false : null);
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'access') return {'allFiles': true};
      if (call.method == 'list') return [];
      if (call.method != 'search') return null;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    for (final compact in [false, true]) {
      await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: HaleyFilesScreen(key: ValueKey(compact), initialPath: 'Download', compact: compact, fileService: files),
      )));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('File actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('search'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextFormField), 'heron');
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('blue-heron.docx'), findsOneWidget);
      expect(find.text('Some files could not be fully searched.'), findsOneWidget);
    }
    expect(files.searches, hasLength(2));
    for (final args in files.searches) {
      expect(args['path'], 'Download');
      expect(args['query'], 'heron');
      expect(args['contents'], isTrue);
      expect(args['includeNames'], isTrue);
    }
  });

  testWidgets('Search cannot interrupt a folder load', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final listing = Completer<List<Object?>>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['shizuku_api', 'haley/hearing', 'haley/files']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (call.method == 'access') return {'allFiles': true};
        if (call.method == 'list') return listing.future;
        return name == 'shizuku_api' ? false : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    await tester.pumpWidget(
      const MaterialApp(home: HaleyFilesScreen(initialPath: 'Download')),
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('File actions'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final entry = find.widgetWithText(PopupMenuItem<String>, 'search');
    expect(tester.widget<PopupMenuItem<String>>(entry).enabled, isFalse);
    await tester.tap(find.text('search'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(TextFormField), findsNothing);
    listing.complete([
      {'path': 'Download/fixture.txt', 'name': 'fixture.txt', 'directory': false},
    ]);
    await tester.pump();
    await tester.tapAt(const Offset(12, 450));
    await tester.pumpAndSettle();
    expect(find.text('fixture.txt'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    expect(tester.widget<PopupMenuItem<String>>(entry).enabled, isTrue);
  });

  testWidgets('Files restores the visible row after Android settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['shizuku_api', 'haley/hearing', 'haley/files']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (call.method == 'access') return {'allFiles': true};
        if (call.method == 'list')
          return [
            for (var i = 100; i < 200; i++)
              {'path': 'Download/$i', 'name': '$i', 'directory': true},
          ];
        return name == 'shizuku_api' ? false : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    await tester.pumpWidget(
      const MaterialApp(home: HaleyFilesScreen(initialPath: 'Download')),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -900));
    await tester.pumpAndSettle();
    double position() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          ),
        )
        .position
        .pixels;
    final before = position();
    expect(before, greaterThan(0));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(position(), before);
  });

  testWidgets(
    'a compact Files card reads back the folder and waits for approval',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('haley/files');
      final made = <String>[];
      for (final name in ['shizuku_api', 'haley/hearing', 'haley/models']) {
        final bridge = MethodChannel(name);
        messenger.setMockMethodCallHandler(
          bridge,
          (_) async => name == 'shizuku_api' ? false : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
      }
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'access') return {'allFiles': true};
        if (call.method == 'list') return [];
        if (call.method == 'mkdir') made.add(call.arguments['path'] as String);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HaleyFilesScreen(initialPath: 'Download', compact: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('File actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('mkdir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextFormField), 'Garden');
      await tester.tap(find.text('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Make a folder called Garden in Download?'), findsOneWidget);
      expect(made, isEmpty);
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(made, ['Download/Garden']);
    },
  );

  testWidgets(
    'Parent stays inside the approved folder and its breadcrumb is readable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final folderCalls = <String>[];
      const channel = MethodChannel('haley/files');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const shizuku = MethodChannel('shizuku_api');
      const hearing = MethodChannel('haley/hearing');
      messenger.setMockMethodCallHandler(shizuku, (_) async => false);
      messenger.setMockMethodCallHandler(hearing, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(shizuku, null);
        messenger.setMockMethodCallHandler(hearing, null);
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'access') {
          return {'allFiles': true};
        }
        expect(call.method, 'listTree');
        final folder = call.arguments['folder'] as String;
        folderCalls.add(folder);
        return {'items': <Object?>[], 'total': 0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        const MaterialApp(
          home: HaleyFilesScreen(initialPath: '@approved/Reports'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Approved folder'), findsOneWidget);
      expect(find.text('@approved'), findsNothing);
      final parent = find.widgetWithIcon(IconButton, Icons.arrow_upward);
      expect(tester.widget<IconButton>(parent).onPressed, isNotNull);

      await tester.tap(parent);
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(parent).onPressed, isNull);
      expect(folderCalls, ['Reports', '']);
      expect(find.text('Shared storage'), findsNothing);
    },
  );

  testWidgets(
    'approved Open passes the exact selected path and does not fall back',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const files = MethodChannel('haley/files');
      const doc = MethodChannel('haley/document');
      const shizuku = MethodChannel('shizuku_api');
      const hearing = MethodChannel('haley/hearing');
      final docCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(shizuku, (_) async => false);
      messenger.setMockMethodCallHandler(hearing, (_) async => null);
      messenger.setMockMethodCallHandler(files, (call) async {
        if (call.method == 'access') return {'allFiles': false};
        expect(
          call.method,
          'listTree',
          reason: 'never switch to shared storage or ask for a grant',
        );
        expect(call.arguments, {'folder': 'Reports'});
        return {
          'items': [
            {
              'path': 'Reports/budget.pdf',
              'directory': false,
              'openKey': 'selected-report',
            },
            {
              'path': 'Archive/budget.pdf',
              'directory': false,
              'openKey': 'different-report',
            },
            {'path': 'Reports/old.pdf', 'directory': false},
          ],
          'total': 3,
        };
      });
      messenger.setMockMethodCallHandler(doc, (call) async {
        docCalls.add(call);
        return {'status': 'REVOKED'};
      });
      addTearDown(() {
        for (final c in [files, doc, shizuku, hearing]) {
          messenger.setMockMethodCallHandler(c, null);
        }
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: HaleyFilesScreen(initialPath: '@approved/Reports'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('budget.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('File actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(docCalls.single.method, 'openFromFolder');
      expect(docCalls.single.arguments, {
        'name': 'Reports/budget.pdf',
        'openKey': 'selected-report',
      });
      expect(
        find.text(
          'That folder selection is no longer current. Refresh Files and select again.',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('slow approved Open does not take over a different folder', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const files = MethodChannel('haley/files');
    const doc = MethodChannel('haley/document');
    const shizuku = MethodChannel('shizuku_api');
    const hearing = MethodChannel('haley/hearing');
    final open = Completer<Map<String, Object?>>();
    final docCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(shizuku, (_) async => false);
    messenger.setMockMethodCallHandler(hearing, (_) async => null);
    messenger.setMockMethodCallHandler(files, (call) async {
      if (call.method == 'access') return {'allFiles': false};
      final folder = call.arguments['folder'] as String;
      return {
        'items': folder == 'Reports'
            ? [
                {
                  'path': 'Reports/budget.pdf',
                  'directory': false,
                  'openKey': 'old-report',
                },
              ]
            : [
                {'path': 'Archive', 'directory': true},
              ],
        'total': 1,
      };
    });
    messenger.setMockMethodCallHandler(doc, (call) async {
      docCalls.add(call);
      return call.method == 'openFromFolder' ? await open.future : null;
    });
    addTearDown(() {
      for (final c in [files, doc, shizuku, hearing]) {
        messenger.setMockMethodCallHandler(c, null);
      }
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: HaleyFilesScreen(initialPath: '@approved/Reports'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('budget.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(docCalls.single.arguments, {
      'name': 'Reports/budget.pdf',
      'openKey': 'old-report',
    });
    await tester.tap(find.byTooltip('Parent folder'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Archive'), findsOneWidget);

    open.complete({
      'status': 'OK',
      'captureId': 'synthetic-capture',
      'sha256':
          '0000000000000000000000000000000000000000000000000000000000000000',
      'kind': 'application/pdf',
      'name': 'budget.pdf',
    });
    await tester.pumpAndSettle();
    expect(find.text('Archive'), findsOneWidget);
    expect(find.text('budget.pdf'), findsNothing);
    expect(find.text('Open document'), findsNothing);
  });

  testWidgets('a touch action uses the voice path: plain read-back, then an undo entry', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/files');
    final calls = <String>[];
    for (final name in ['shizuku_api', 'haley/hearing', 'haley/models', 'haley/undo']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (_) async => name == 'shizuku_api' ? false : null);
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'access') return {'allFiles': true};
      if (call.method == 'list') {
        return [
          {'path': 'Download/notes.txt', 'name': 'notes.txt', 'directory': false, 'size': 3},
        ];
      }
      calls.add('${call.method} ${call.arguments['path']}');
      return call.method == 'trash' ? 'ticket-1' : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final before = HaleyUndo.instance.marks;
    await tester.pumpWidget(const MaterialApp(home: HaleyFilesScreen(initialPath: 'Download')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('trash'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Put notes.txt from Download in the trash? You can bring it back.'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text('Confirm'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(calls, ['trash Download/notes.txt']);
    expect(HaleyUndo.instance.marks, greaterThan(before));
  });

  testWidgets('a tab change while the destination is asked leaves the files alone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/files');
    final calls = <String>[];
    for (final name in ['shizuku_api', 'haley/hearing', 'haley/models', 'haley/undo']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (_) async => name == 'shizuku_api' ? false : null);
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'access') return {'allFiles': true};
      if (call.method == 'list') return [{'path': 'Download/notes.txt', 'name': 'notes.txt', 'directory': false, 'size': 3}];
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final before = HaleyUndo.instance.marks;
    await tester.pumpWidget(const MaterialApp(home: HaleyFilesScreen(initialPath: 'Download')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('copy'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    HaleyFilesView.instance.newTab(); // the list changes under the open question
    await tester.enterText(find.byType(TextFormField), 'Documents');
    await tester.tap(find.text('Continue'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    if (find.text('Confirm').evaluate().isNotEmpty) {
      await tester.tap(find.text('Confirm'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }
    expect(calls, isEmpty);
    expect(HaleyUndo.instance.marks, before);
    expect(find.text('The list changed, so I did nothing. Pick the files again.'), findsOneWidget);
  });

  testWidgets('a folder change while the progress indicator opens leaves the files alone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('haley/files');
    final calls = <String>[];
    final started = Completer<void>();
    for (final name in ['shizuku_api', 'haley/hearing', 'haley/models', 'haley/undo']) {
      final bridge = MethodChannel(name);
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (name == 'haley/models' && call.method == 'progressStart') await started.future;
        return name == 'shizuku_api' ? false : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(bridge, null));
    }
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'access') return {'allFiles': true};
      if (call.method == 'list') return [{'path': 'Download/notes.txt', 'name': 'notes.txt', 'directory': false, 'size': 3}];
      calls.add(call.method);
      return 'ticket';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const MaterialApp(home: HaleyFilesScreen(initialPath: 'Download')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('trash'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Confirm'));
    await tester.pump(const Duration(milliseconds: 200));
    HaleyFilesView.instance.newTab(); // while the indicator is still opening
    started.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(calls, isEmpty);
    expect(find.text('The list changed, so I did nothing. Pick the files again.'), findsOneWidget);
  });
}
