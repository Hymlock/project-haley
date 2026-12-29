import 'package:private_agent/screens/settings/haley_workflow_draft_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('strict typed draft round trip and ordered graph', () {
    final draft = HaleyWorkflowDraft(const [
      HaleyDraftStep.captureDocument,
      HaleyDraftStep.reviewDraft,
    ]);
    final next = HaleyWorkflowDraft.decode(draft.encode());
    expect(next.steps, draft.steps);
    final link = next.toGraph().connections.values.single;
    expect(link.from, isNot(link.to));
  });

  test('rejects unknown, alternate version, or extra fields', () {
    for (final raw in [
      '{"version":1,"steps":["unknown"]}',
      '{"version":2,"steps":[]}',
      '{"version":1,"steps":[],"granted":true}',
      '{"version":1,"steps":[null]}',
      '{"version":1,"steps":["content://not-a-step"]}',
    ]) {
      expect(() => HaleyWorkflowDraft.decode(raw), throwsFormatException);
    }
    expect(
      () => HaleyWorkflowDraft(List.filled(9, HaleyDraftStep.reviewImage)),
      throwsFormatException,
    );
  });

  testWidgets('Back protects unsaved edits and leaves the saved draft alone', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 810));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _MemoryDraftStore()
      ..value = HaleyWorkflowDraft([HaleyDraftStep.reviewImage]).encode();
    final original = store.value;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => HaleyWorkflowDraftScreen(store: store),
          )),
          child: const Text('Workflow shelf'),
        ),
      )),
    ));
    await tester.tap(find.text('Workflow shelf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add step'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Capture document'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Leave without saving?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('2. Capture document'), findsOneWidget);
    expect(store.value, original);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard edits'));
    await tester.pumpAndSettle();
    expect(find.text('Workflow shelf'), findsOneWidget);
    expect(store.value, original);
  });

  testWidgets('a failed restore does not turn the saved draft into a blank file', (tester) async {
    final original = HaleyWorkflowDraft([HaleyDraftStep.reviewImage]).encode();
    final store = _MemoryDraftStore()
      ..value = original
      ..failLoad = true;
    await tester.pumpWidget(MaterialApp(home: HaleyWorkflowDraftScreen(store: store)));
    await tester.pumpAndSettle();
    expect(find.text('Retry loading draft'), findsOneWidget);
    expect(find.text('Add a step to start.'), findsNothing);
    expect(tester.widget<PopupMenuButton<HaleyDraftStep>>(find.byType(PopupMenuButton<HaleyDraftStep>)).enabled, isFalse);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save draft')).onPressed, isNull);
    expect(store.value, original);
    store.failLoad = false;
    await tester.tap(find.text('Retry loading draft'));
    await tester.pumpAndSettle();
    expect(find.text('1. Review generated image'), findsOneWidget);
    expect(find.text('Retry loading draft'), findsNothing);
    expect(store.value, original);
  });

  testWidgets('phone draft shows only planning controls', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 810));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _MemoryDraftStore();
    final screen = MaterialApp(home: HaleyWorkflowDraftScreen(store: store));
    await tester.pumpWidget(screen);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add step'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Capture document'));
    await tester.pumpAndSettle();
    expect(find.text('1. Capture document'), findsOneWidget);
    expect(store.value, isNull);
    await tester.tap(find.text('Save draft'));
    await tester.pumpAndSettle();
    expect(find.text('Draft saved on this device.'), findsOneWidget);
    expect(HaleyWorkflowDraft.decode(store.value).steps, [
      HaleyDraftStep.captureDocument,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(screen);
    await tester.pumpAndSettle();
    expect(find.text('1. Capture document'), findsOneWidget);
    expect(find.text('Run'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _MemoryDraftStore implements HaleyWorkflowDraftStore {
  String? value;
  bool failLoad = false;
  @override
  Future<String?> load() async {
    if (failLoad) throw StateError('Temporary storage failure');
    return value;
  }
  @override
  Future<void> save(String snapshot) async {
    value = snapshot;
  }
}
