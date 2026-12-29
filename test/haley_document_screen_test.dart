import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_document_screen.dart';
import 'package:private_agent/services/haley_document_workspace.dart';
import 'package:private_agent/services/haley_artifact_store.dart';
import 'package:private_agent/widgets/chart_preview.dart';

const _id = 'cap-qa';
final _sha = List.filled(64, 'a').join();
Map<String, Object> _capture() => {
  'status': 'OK',
  'captureId': _id,
  'sha256': _sha,
};
Map<String, Object> _ocr() => {
  'status': 'OK',
  'captureId': _id,
  'captureSha256': _sha,
  'rows': [
    for (final row in [
      ['Month', 'Rain (mm)'],
      ['Jan', '42'],
      ['Feb', '70'],
    ])
      [
        for (final cell in row) {'text': cell, 'confidence': 0.99},
      ],
  ],
  'questions': const [],
};

class _EmptyArtifacts extends HaleyArtifactStore {
  @override
  Future<List<SavedChart>> list() async => const [];
}

Widget _isolatedScreen() => MaterialApp(
  home: HaleyDocumentScreen(store: _EmptyArtifacts()),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final methods = <String>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, null);
    methods.clear();
  });

  testWidgets(
    'camera consent comes first, chart binds to exact capture, end resets',
    (tester) async {
      messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
        call,
      ) async {
        methods.add(call.method);
        switch (call.method) {
          case 'camera':
            return _capture();
          case 'read':
          case 'current':
            expect(call.arguments, {'captureId': _id, 'sha256': _sha});
            return call.method == 'read' ? _ocr() : _capture();
          case 'reset':
            return null;
          default:
            fail('Unexpected native method: ${call.method}');
        }
      });
      await tester.pumpWidget(_isolatedScreen());
      expect(methods, isEmpty);
      await tester.tap(find.text('Open document camera'));
      await tester.pumpAndSettle();
      expect(methods, ['camera']);
      await tester.tap(find.text('Read table offline'));
      await tester.pumpAndSettle();
      // ListView builds children lazily; scroll rather than assuming the chart
      // is already in the viewport after the table editor was rendered.
      await tester.scrollUntilVisible(
        find.byType(ChartPreview),
        160,
        scrollable: find.descendant(
          of: find.byKey(const Key('document-scroll')),
          matching: find.byType(Scrollable),
        ).first,
      );
      expect(find.byType(ChartPreview), findsOneWidget);
      expect(methods, ['camera', 'read', 'current']);
      final reset = find.text('End and discard temporary photo');
      await tester.scrollUntilVisible(
        reset,
        250,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('document-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(find.byType(ChartPreview), findsNothing);
      expect(methods.last, 'reset');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('present opens and reuses the existing shared editor route', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final workspace = HaleyDocumentWorkspace();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: const Scaffold(body: Text('Home')),
    ));
    final first = HaleyDocumentScreen.present(navigator.currentState!, workspace);
    await tester.pumpAndSettle();
    expect(await first, isTrue);
    expect(find.byType(HaleyDocumentScreen), findsOneWidget);
    final state = tester.state(find.byType(HaleyDocumentScreen));
    expect(await HaleyDocumentScreen.present(navigator.currentState!, workspace), isTrue);
    expect(tester.state(find.byType(HaleyDocumentScreen)), same(state));
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(HaleyDocumentScreen), findsNothing);
  });

  testWidgets('cancelled camera never reads or presents a chart', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
      call,
    ) async {
      methods.add(call.method);
      return call.method == 'camera' ? {'status': 'CANCELLED'} : null;
    });
    await tester.pumpWidget(_isolatedScreen());
    await tester.tap(find.text('Open document camera'));
    await tester.pumpAndSettle();
    expect(find.text('Camera closed without a photo.'), findsOneWidget);
    expect(find.text('Read table offline'), findsNothing);
    expect(methods, ['camera']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('backgrounding invalidates an in-flight OCR result', (
    tester,
  ) async {
    final late = Completer<Object?>();
    messenger.setMockMethodCallHandler(HaleyDocumentScreen.channel, (
      call,
    ) async {
      methods.add(call.method);
      return switch (call.method) {
        'camera' => _capture(),
        'read' => late.future,
        _ => null,
      };
    });
    await tester.pumpWidget(_isolatedScreen());
    await tester.tap(find.text('Open document camera'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read table offline'));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    late.complete(_ocr());
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(ChartPreview), findsNothing);
    expect(find.text('No document open.'), findsOneWidget);
    expect(methods, ['camera', 'read', 'reset']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
