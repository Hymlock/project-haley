import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_memory_hub_sheet.dart';
import 'package:private_agent/services/device_semantic_scorer.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryAccessBackend extends FakeMemoryBackend {
  bool denyReads = false;
  @override
  Future<BackendSnapshot> load() async => denyReads ? const BackendSnapshot(BackendStatus.busy, 0) : super.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hub = HaleyMemory.instance;
  late _MemoryAccessBackend backend;
  const ownerLine = 'The synthetic meeting looked at the violet telescope.';
  const privateReply = 'Details of a fictional source shown only in full.';

  Future<void> open(WidgetTester t, {String search = '', List<Map<String, Object?>>? episodes}) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await t.binding.setSurfaceSize(const Size(420, 3000));
    addTearDown(() => t.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    backend = _MemoryAccessBackend();
    final memory = await OwnerMemory.openBackend(backend);
    hub.useForTest(() async => memory);
    HaleyPersonalityGrowth.instance.useMemoryForTest(hub.memory);
    await hub.init();
    expect(await memory.commitLayers((_) => {
      'episodes': episodes ?? [
        {'at': DateTime(2026, 12, 16).millisecondsSinceEpoch, 'u': ownerLine, 'h': privateReply},
      ],
      'summaries': [
        {'at': 2, 'day': '2026-12-16', 'n': 1, 'topics': 'fictional summary',
          'first': 'Fictional first request with a private detail.'},
      ],
    }, MemorySource.ownerTyped), isNull);
    expect(hub.episodes.length, episodes?.length ?? 1);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet(initialSearch: search))));
    await t.pumpAndSettle();
  }

  testWidgets('a full exchange cannot stay readable or reopen itself after leaving the app', (t) async {
    await open(t);
    final row = find.text(ownerLine);
    await t.scrollUntilVisible(row.hitTestable(), 350, scrollable: find.byType(Scrollable).first);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.text(privateReply), findsOneWidget);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(find.text(privateReply), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text(privateReply), findsNothing, reason: 'resuming does not revive the old dialog');
  });

  testWidgets('returning to Memory does not paint history erased by another engine', (t) async {
    await open(t);
    expect(hub.episodes.single['u'], ownerLine);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    final writer = await OwnerMemory.openBackend(backend);
    expect(await writer.commitLayers((layers) => {
      ...layers, 'episodes': [],
    }, MemorySource.ownerTyped), isNull);
    expect(hub.episodes, isNotEmpty, reason: 'the old foreground snapshot has not refreshed yet');

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(hub.episodes, isEmpty, reason: 'resume must re-read the actual store, not only hide its stale view');
  });

  testWidgets('a failed sealed-store read offers a retry without displaying the old snapshot', (t) async {
    await open(t);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    backend.denyReads = true;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('Could not reopen encrypted memory.'), findsOneWidget);
    expect(find.text(ownerLine), findsNothing);
    backend.denyReads = false;
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('Her memory'), findsOneWidget);
    expect(hub.episodes.single['u'], ownerLine);
  });

  testWidgets('the Memory control requests older local matches and shows the verified scope', (t) async {
    const olderWords = 'I put the camera bellows on the top shelf.';
    final old = hub.scorer;
    hub.scorer = DeviceSemanticScorer((_, keys, texts) async =>
        [for (final text in texts) text.contains('camera bellows') ? 0.9 : 0.0]);
    addTearDown(() => hub.scorer = old);
    await open(t, search: 'photographic equipment', episodes: [
      for (var i = 0; i < 31; i++)
        {'at': i + 1, 'u': i == 0 ? olderWords : 'Unrelated archive entry $i.', 'h': 'Noted.'},
    ]);
    final findRelated = find.text('Find related conversations');
    await t.scrollUntilVisible(findRelated.hitTestable(), 350, scrollable: find.byType(Scrollable).first);
    await t.tap(findRelated);
    await t.pumpAndSettle();
    expect(find.textContaining('checked 24 of 31'), findsOneWidget);
    expect(find.text(olderWords), findsNothing);
    final next = find.text('Search older conversations');
    await t.scrollUntilVisible(next.hitTestable(), 350, scrollable: find.byType(Scrollable).first);
    await t.tap(next);
    await t.pumpAndSettle();
    expect(find.textContaining('checked 31 saved exchanges'), findsOneWidget);
    expect(find.text(olderWords), findsOneWidget);
    expect(next, findsNothing);
  });

  testWidgets('a pending memory delete cannot be confirmed after leaving the app', (t) async {
    await open(t);
    final openDelete = find.byTooltip('Delete this conversation');
    await t.scrollUntilVisible(openDelete.hitTestable(), 350, scrollable: find.byType(Scrollable).first);
    await t.tap(openDelete);
    await t.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Delete'), findsOneWidget);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Delete'), findsNothing);
    expect(hub.episodes.single['u'], ownerLine);
  });
}