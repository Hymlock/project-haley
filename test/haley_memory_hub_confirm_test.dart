import 'dart:convert';
import 'dart:async';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_memory_history_filter.dart';

import 'package:flutter/material.dart';
import 'package:private_agent/services/device_semantic_scorer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_memory_hub_sheet.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hub = HaleyMemory.instance;
  const first = <String, Object?>{'at': 100, 'u': 'One', 'h': 'Reply one'};
  const second = <String, Object?>{'at': 100, 'u': 'Two', 'h': 'Reply two'};
  late FakeMemoryBackend backend;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = FakeMemoryBackend();
    hub.useForTest(() => OwnerMemory.openBackend(backend));
    HaleyPersonalityGrowth.instance.useMemoryForTest(hub.memory);
    await hub.init();
    final memory = (await hub.memory())!;
    expect(
      await memory.commitLayers(
        (_) => {
          'episodes': [first, second],
        },
        MemorySource.ownerTyped,
      ),
      isNull,
    );
  });

  test(
    'exact review protects same-time neighbors and rejects stale target',
    () async {
      final stale = {...first, 'h': 'An older revision'};
      expect(await hub.forgetEpisode(stale), contains('Nothing was deleted'));
      expect(hub.episodes, hasLength(2));
      expect(await hub.forgetEpisode(first), isNull);
      expect(hub.episodes.single['u'], 'Two');
      expect(await hub.forgetEpisode(first), contains('Nothing was deleted'));
    },
  );

  test('exchange erase fences stale backup, nested undo and replay without removing a neighbor', () async {
    final memory = (await hub.memory())!;
    final selected = {...first, 'turnId': 'a' * 32};
    final other = {...second, 'turnId': 'b' * 32};
    final summary = {'at': 100, 'day': '1970-01-01', 'n': 1, 'topics': 'First conversation', 'first': 'One'};
    expect(await memory.commitLayers((_) => {
      'episodes': [selected, other],
      'summaries': [summary],
      'tidyUndo': [{'entries': [], 'episodes': [selected, other], 'summaries': [summary]}],
      'pendingLearning': [selected['turnId'], other['turnId']],
    }, MemorySource.ownerTyped), isNull);
    final backup = backend.payload!;
    final era = memory.shadowEra;
    expect(await hub.forgetEpisode(selected), isNull);
    expect(hub.episodes.single['u'], 'Two');
    expect(hub.summaries, isEmpty);
    expect((memory.layers['tidyUndo'] as List).single['episodes'], [other]);
    expect(memory.layers['pendingLearning'], [other['turnId']]);
    expect(memory.shadowEra, isNot(era));
    expect(memory.forgottenIds.where((id) => id.startsWith('episodes:')), hasLength(1));
    expect(jsonEncode(memory.outbox.toJson()), isNot(contains('Reply one')));
    final guarded = await OwnerMemory.carryErasures(backup, backend.payload);
    expect(guarded, isNotNull);
    final reopened = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = guarded..version = 1);
    expect((reopened.layers['episodes'] as List).single['u'], 'Two');
    expect((reopened.layers['tidyUndo'] as List).single['episodes'], [other]);
    expect(reopened.layers['summaries'], isEmpty);
    expect(reopened.layers.containsKey('pendingLearning'), isFalse);
  });

  test('a learned fact changed elsewhere cannot be overwritten or erased from stale review', () async {
    expect(await hub.put('fixture shelf', 'first', MemoryKind.fact), isNull);
    final stale = (await hub.memory())!.live.singleWhere((e) => e.subject == 'fixture shelf');
    expect(await hub.put('fixture shelf', 'second', MemoryKind.fact), isNull);
    expect(await hub.put('fixture shelf', 'third', MemoryKind.fact, reviewed: stale), contains('Nothing changed.'));
    expect(await hub.forget('fixture shelf', reviewed: stale), contains('Nothing changed.'));
    expect((await hub.memory())!.live.singleWhere((e) => e.subject == 'fixture shelf').value, 'second');
  });

  test('owner criteria precede related candidate cap and lock stops disclosure', () async {
    final memory = (await hub.memory())!;
    expect(await memory.commitLayers((_) => {
      'episodes': [
        {'at': 120, 'u': 'Ann Lee has a ceramic planter', 'h': 'answer'},
        for (var i = 0; i < 32; i++) {'at': 130 + i, 'u': 'Another ceramic planter $i', 'h': 'Ann Lee'},
      ],
    }, MemorySource.ownerTyped), isNull);
    final before = hub.scorer;
    hub.scorer = _RelatedHistoryScorer();
    addTearDown(() => hub.scorer = before);
    final f = MemoryHistoryFilter('', person: 'Ann Lee', topic: 'planter');
    Future<RelatedMemoryExchanges?> search() => hub.findRelatedExchanges('plants', includeOwnerText: f.matchesOwner);
    final result = await search();
    expect(result!.total, 1);
    expect(result.ids, [HaleyMemory.exchangeSearchId(hub.episodes.first)]);
    expect(await runZoned(search, zoneValues: {HaleyExperience.lockedZoneKey: true}), isNull);
    var locked = false;
    hub.scorer = _RelatedHistoryScorer(during: () async { locked = true; });
    expect(await runZoned(search, zoneValues: {HaleyExperience.lockedZoneKey: () => locked}), isNull);
    expect(locked, isTrue);
    hub.scorer = _RelatedHistoryScorer(during: () async {
      expect(await hub.forgetEpisode(hub.episodes.first), isNull);
    });
    expect(await search(), isNull);
    expect(hub.episodes, hasLength(32));
    expect((await search())!.ids, isEmpty);
  });

  testWidgets('a prefilled local search shows only its matching exchange and clears at lock or leave', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet(initialSearch: 'one'))));
    await tester.pumpAndSettle();
    expect(find.text('One'), findsOneWidget);
    expect(find.text('Two'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('One'), findsNothing);
    expect(find.text('Two'), findsNothing);
    expect(find.textContaining('Private search cleared'), findsOneWidget);
  });

  testWidgets('keyboard, kind, date, name and topic intersect without merging namesakes', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final day = DateTime(2026, 1, 12);
    final next = DateTime(2026, 1, 13);
    const first = 'Alex Kim planned the art fair at school';
    const second = 'Alex Kim planned the art fair at work';
    const outside = 'Alex Kim planned the art fair last month';
    final memory = (await hub.memory())!;
    expect(await memory.commitLayers((_) => {
      'episodes': [
        {'at': day.millisecondsSinceEpoch, 'u': first, 'h': 'The blue tent'},
        {'at': next.millisecondsSinceEpoch - 1, 'u': second, 'h': 'The blue van'},
        {'at': next.millisecondsSinceEpoch, 'u': outside, 'h': 'The blue bus'},
        {'at': day.millisecondsSinceEpoch, 'u': 'Alex Kim planned the art fair elsewhere', 'h': 'Green'},
      ],
    }, MemorySource.ownerTyped), isNull);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())));
    await tester.pumpAndSettle();
    Future<void> submit(Finder field, String value) async {
      await tester.enterText(field, value);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }
    await submit(find.byKey(const ValueKey('memoryHistorySearch')), 'blue');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Conversations'));
    await tester.pumpAndSettle();
    for (final entry in {'Person': 'Alex Kim', 'Topic': 'art fair'}.entries) {
      await tester.tap(find.widgetWithText(ActionChip, entry.key));
      await tester.pumpAndSettle();
      await submit(find.byType(TextFormField), entry.value);
    }
    await tester.tap(find.text('Dates'));
    await tester.pumpAndSettle();
    Navigator.pop(tester.element(find.byType(DateRangePickerDialog)), DateTimeRange(start: day, end: day));
    await tester.pumpAndSettle();
    expect(find.text(first), findsOneWidget);
    expect(find.text(second), findsOneWidget);
    expect(find.text(outside), findsNothing);
    expect(find.textContaining('elsewhere'), findsNothing);
    await tester.tap(find.byTooltip('Remove dates'));
    await tester.pumpAndSettle();
    expect(find.text(outside), findsOneWidget);
    expect(find.textContaining('elsewhere'), findsNothing);
    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove Topic'), findsNothing);
    expect(find.byTooltip('Remove Person'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('owner filters narrow conversations, can be removed, and invalidate an open source', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final memory = (await hub.memory())!;
    const target = 'Ann Lee discussed the blue moon';
    const other = 'Ann Lee mentioned gardening';
    const replyOnly = 'We discussed the blue moon';
    expect(await memory.commitLayers((_) => {
      'episodes': [
        {'at': 10, 'u': target, 'h': 'Full source'},
        {'at': 11, 'u': other, 'h': 'blue moon'},
        {'at': 12, 'u': replyOnly, 'h': 'Ann Lee'},
      ],
    }, MemorySource.ownerTyped), isNull);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())));
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    await tap(find.widgetWithText(ChoiceChip, 'Conversations'));
    for (final entry in {'Person': 'Ann Lee', 'Topic': 'blue moon'}.entries) {
      await tap(find.widgetWithText(ActionChip, entry.key));
      await tester.enterText(find.byType(TextFormField), entry.value);
      await tap(find.text('Apply'));
    }
    expect(find.text(other), findsNothing);
    expect(find.text(replyOnly), findsNothing);
    await tap(find.text(target));
    expect(find.text('Full source'), findsOneWidget);
    expect(await hub.forgetEpisode(hub.episodes.first), isNull);
    await tester.pumpAndSettle();
    expect(find.text('Full source'), findsNothing);
    await tap(find.text('Close'));
    await tap(find.byTooltip('Remove Topic'));
    expect(find.text(other), findsOneWidget);
    expect(find.text(replyOnly), findsNothing);
    await tap(find.byTooltip('Remove Person'));
    expect(find.text(replyOnly), findsOneWidget);
    expect(find.text(target), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed local encoder keeps exact search visible without claiming a semantic scan', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final before = hub.scorer;
    hub.scorer = DeviceSemanticScorer((_, keys, texts) async => List.filled(texts.length, double.nan));
    addTearDown(() => hub.scorer = before);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('memoryHistorySearch')), 'One');
    await tester.tap(find.byTooltip('Search memory'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Find related conversations'));
    await tester.tap(find.text('Find related conversations'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Related search is unavailable'), findsOneWidget);
    expect(find.textContaining('Related search checked'), findsNothing);
    expect(find.widgetWithText(ListTile, 'One'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Two'), findsNothing);
  });

  testWidgets('related search adds grounded local matches without changing exact word search', (tester) async {
    await tester.binding.setSurfaceSize(const Size(820, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final before = hub.scorer;
    hub.scorer = _RelatedHistoryScorer();
    addTearDown(() => hub.scorer = before);
    await hub.recordEpisode('A ceramic planter belongs on the porch.', 'This is the entire reply.');
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('memoryHistorySearch')), 'potted plants');
    await tester.tap(find.byTooltip('Search memory'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'A ceramic planter belongs on the porch.'), findsNothing);
    await tester.ensureVisible(find.text('Find related conversations'));
    await tester.tap(find.text('Find related conversations'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'A ceramic planter belongs on the porch.'), findsOneWidget);
    expect(find.textContaining('Related search checked'), findsOneWidget);
    expect(find.textContaining('keeps the newest full exchanges within 2 MiB'), findsOneWidget);
  });

  testWidgets('search finds an older exchange, opens its source, and erases only the reviewed result', (tester) async {
    await tester.binding.setSurfaceSize(const Size(820, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final memory = (await hub.memory())!;
    expect(await memory.commitLayers((_) => {
      'episodes': [
        {'at': 10, 'u': 'A rare cobalt telescope', 'h': 'The full source answer'},
        for (var i = 0; i < 37; i++) {'at': i + 11, 'u': 'Other exchange $i', 'h': 'Unrelated'},
      ],
    }, MemorySource.ownerTyped), isNull);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('memoryHistorySearch')), 'cobalt');
    await tester.tap(find.byTooltip('Search memory'));
    await tester.pumpAndSettle();
    final old = find.widgetWithText(ListTile, 'A rare cobalt telescope');
    expect(old, findsOneWidget);
    expect(find.text('Other exchange 36'), findsNothing);
    await tester.ensureVisible(old);
    await tester.tap(old);
    await tester.pumpAndSettle();
    expect(find.text('The full source answer'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: old, matching: find.byTooltip('Delete this conversation')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(old, findsNothing);
    expect(hub.episodes, hasLength(37));
    expect(hub.episodes.last['u'], 'Other exchange 36');
  });

  testWidgets(
    'cancel preserves saved exchange and confirm deletes only that exchange',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(820, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())),
      );
      await tester.pumpAndSettle();
      final row = find.widgetWithText(ListTile, 'One');
      final remove = find.descendant(
        of: row,
        matching: find.byTooltip('Delete this conversation'),
      );
      await tester.scrollUntilVisible(remove, 150,
          scrollable: find.descendant(of: find.byKey(const ValueKey('memoryHubScroll')),
              matching: find.byType(Scrollable)).first);
      await tester.ensureVisible(remove); // wholly on screen, not only its edge
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Delete this conversation?'), findsOneWidget);
      expect(hub.episodes, hasLength(2));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(hub.episodes, hasLength(2));
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(hub.episodes.single['u'], 'Two');
    },
  );
}

class _RelatedHistoryScorer implements SemanticScorer {
  _RelatedHistoryScorer({this.during});
  final Future<void> Function()? during;

  @override
  Future<Map<String, double>> score(String query, List<MemoryEntry> rows) async {
    await during?.call();
    return {
      for (final row in rows)
        if (row.subject.contains('ceramic planter') && row.value.isEmpty) row.id: 0.91,
    };
  }
}
