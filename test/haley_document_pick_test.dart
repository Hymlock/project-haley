import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';
import 'package:private_agent/services/chart_data.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/services/haley_document_voice.dart';
import 'package:private_agent/widgets/chart_preview.dart';

final _sha = List.filled(64, 'c').join();

class _MemoryStore extends HaleyArtifactStore {
  final items = <SavedChart>[];
  @override
  Future<SavedChart> save(
    ChartData data,
    ArtifactSource source, {
    DateTime? now,
  }) async {
    final s = SavedChart(
      id: 'chart-${items.length.toString().padLeft(16, '0')}',
      savedAt: DateTime.utc(2026, 1, 1 + items.length),
      source: source,
      data: ChartData.fromJson(data.toJson()),
    );
    items.insert(0, s);
    return s;
  }

  @override
  Future<List<SavedChart>> list() async => List.of(items);
  @override
  Future<bool> delete(String id) async {
    final n = items.length;
    items.removeWhere((e) => e.id == id);
    return items.length < n;
  }
}

Map<String, Object> _page(int page) => {
  'status': 'OK',
  'captureId': 'doc-$page',
  'sha256': _sha,
  'kind': 'application/pdf',
  'page': page,
  'pages': 3,
  'name': 'Rainfall.pdf',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, null),
  );

  testWidgets('pick a PDF, turn a page, read, save, reopen and delete', (
    tester,
  ) async {
    final methods = <String>[];
    var current = 0;
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
      call,
    ) async {
      methods.add(call.method);
      switch (call.method) {
        case 'pick':
          return _page(current = 0);
        case 'page':
          expect(call.arguments, {'page': 1, 'captureId': 'doc-0', 'sha256': _sha});
          return _page(current = 1);
        case 'current':
          return _page(current);
        case 'read':
          return {
            'status': 'OK',
            'captureId': 'doc-$current',
            'captureSha256': _sha,
            'rows': [
              for (final row in [
                ['Month', 'Rain (mm)'],
                ['Jan', '42'],
                ['Feb', '70'],
              ])
                [
                  for (final c in row) {'text': c, 'confidence': 0.99},
                ],
            ],
            'questions': const [],
          };
        case 'reset':
          return null;
      }
      fail('Unexpected native method: ${call.method}');
    });
    final store = _MemoryStore();
    await tester.pumpWidget(
      MaterialApp(home: HaleyDocumentScreen(store: store)),
    );
    await tester.pumpAndSettle();
    expect(methods, isEmpty);
    expect(find.text('No saved charts yet.'), findsWidgets);

    await tester.tap(find.text('Open image or PDF'));
    await tester.pumpAndSettle();
    expect(find.text('Page 1 of 3'), findsOneWidget);
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 3'), findsOneWidget);

    await tester.tap(find.text('Read table offline'));
    await tester.pumpAndSettle();
    expect(find.byType(ChartPreview), findsOneWidget);
    final save = find.text('Save chart');
    await tester.scrollUntilVisible(
      save,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('document-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(store.items.single.source.describe, 'Rainfall.pdf, page 2 of 3');
    expect(find.text('Chart saved'), findsOneWidget);
    expect(
      methods.where((m) => m.contains('send') || m == 'reviewOriginal'),
      isEmpty,
    );

    final tile = find.byKey(ValueKey('saved-chart-${store.items.single.id}'));
    await tester.scrollUntilVisible(
      tile.hitTestable(),
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('document-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(tile.hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(ChartPreview), findsOneWidget);
    await tester.tap(find.byTooltip('Delete saved chart'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(store.items, isEmpty);
    expect(
      find.text('No saved charts yet.', skipOffstage: false),
      findsOneWidget,
    );
  });

  testWidgets('voice pick runs the same button path once', (tester) async {
    final methods = <String>[];
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
      call,
    ) async {
      methods.add(call.method);
      return call.method == 'pick'
          ? {'status': 'CANCELLED', 'spoken': 'No file was chosen.'}
          : null;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: HaleyDocumentScreen(
          store: _MemoryStore(),
          initialAction: HaleyDocumentAction.pick,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(methods, ['pick']);
    expect(find.text('No file was chosen.'), findsOneWidget);
  });

  testWidgets(
    'documents in the approved Haley folder open through the same path',
    (tester) async {
      final methods = <String>[];
      messenger.setMockMethodCallHandler(const MethodChannel('haley/files'), (
        call,
      ) async {
        expect(call.method, 'listSelectedFolder');
        return {
          'items': [
            {'name': 'Rainfall.pdf', 'directory': false, 'openKey': 'b' * 64},
            {'name': 'notes.docx', 'directory': false},
            {'name': 'Archive', 'directory': true},
          ],
          'more': false,
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('haley/files'),
          null,
        ),
      );
      messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
        call,
      ) async {
        methods.add(call.method);
        if (call.method == 'openFromFolder') {
          expect(call.arguments, {'name': 'Rainfall.pdf', 'openKey': 'b' * 64});
          return _page(0);
        }
        if (call.method == 'reset') return null;
        fail('Unexpected native method: ${call.method}');
      });
      await tester.pumpWidget(
        MaterialApp(home: HaleyDocumentScreen(store: _MemoryStore())),
      );
      await tester.pumpAndSettle();
      expect(find.text('From your Haley folder'), findsOneWidget);
      final scroller = find.byWidgetPredicate(
        (widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down,
      );
      await tester.scrollUntilVisible(find.text('notes.docx'), 160, scrollable: scroller);
      expect(find.text('notes.docx'), findsOneWidget);
      expect(find.text('Archive'), findsNothing);
      await tester.ensureVisible(find.text('Rainfall.pdf'));
      await tester.tap(find.text('Rainfall.pdf'));
      await tester.pumpAndSettle();
      expect(methods, ['openFromFolder']);
      expect(find.text('Page 1 of 3'), findsOneWidget);
    },
  );
}
