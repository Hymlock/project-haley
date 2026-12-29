import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/device_semantic_scorer.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_memory_history_filter.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/semantic');
  final hub = HaleyMemory.instance;
  const words = 'I moved the cobalt telescope to the balcony';
  const query = 'cobalt telescope balcony';
  late OwnerMemory memory;
  late FakeMemoryBackend backend;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = FakeMemoryBackend();
    memory = await OwnerMemory.openBackend(backend);
    hub.useForTest(() async => memory);
    final old = hub.scorer;
    hub.scorer = DeviceSemanticScorer();
    addTearDown(() {
      hub.scorer = old;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
    await hub.init();
    await hub.recordEpisode(words, 'Saved.');
  });

  test('a long archive keeps local meaning matching and scans older exact words', () async {
    final start = DateTime(2026, 12, 1).millisecondsSinceEpoch;
    expect(await memory.commitLayers((_) => {
      'episodes': [
        {'at': start, 'u': 'I catalogued the xylophone schematics.', 'h': 'Stored.'},
        for (var i = 1; i < 540; i++)
          {'at': start + i, 'u': 'Synthetic archive note number $i about garden tools.', 'h': 'Recorded.'},
        {'at': start + 540, 'u': 'The injured sparrow is in the wooden box.', 'h': 'Noted.'},
      ],
    }, MemorySource.ownerTyped), isNull);
    var sent = 0;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'score') return null;
      final rows = (call.arguments as Map)['texts'] as List;
      sent = rows.length;
      return [for (final row in rows) '$row'.contains('injured sparrow') ? 0.92 : 0.0];
    });
    final likely = await hub.recall('hurt little bird');
    expect(likely.any((row) => row.text.contains('injured sparrow')), isTrue);
    expect(sent, inInclusiveRange(1, 64));
    final exact = await hub.recall('xylophone schematics');
    expect(exact.any((row) => row.text.contains('xylophone schematics')), isTrue);
  });

  test('a slow local encoder leaves time to return a grounded word match', () async {
    final slow = Completer<List<double>>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
      if (call.method != 'score') return Future.value(null);
      final budget = (call.arguments as Map)['budgetMs'] as int;
      expect(budget, inInclusiveRange(1, 150));
      return slow.future;
    });
    try {
      final prompt = await hub.prepare(query, semanticBudget: const Duration(milliseconds: 450));
      expect(prompt, contains(words));
    } finally {
      slow.complete([0.0]);
    }
  });

  for (final failure in ['absent', 'UNAVAILABLE', 'FAILED', 'short', 'nan', 'infinite', 'range']) {
    test('offline recall and archive survive $failure encoder', () async {
      var calls = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'score');
        return switch (failure) {
          'absent' => throw MissingPluginException(),
          'short' => <double>[],
          'nan' => [double.nan],
          'infinite' => [double.infinity],
          'range' => [1.2],
          _ => throw PlatformException(code: failure),
        };
      });
      final hits = await hub.recall(query);
      expect(hits.any((row) => row.text.contains(words)), isTrue);
      expect(await hub.findRelatedExchanges(query), isNull);
      expect(calls, 2);
      final filter = MemoryHistoryFilter(query, topic: 'cobalt telescope');
      expect(hub.episodes.where((row) => filter.matchesOwner(row['u']) &&
          filter.matches([row['u'], row['h']])), hasLength(1));
    });
  }

  test('without an encoder recency breaks ties and the best hit links a fact', () async {
    expect(await memory.commitChanges(
      source: MemorySource.ownerTyped,
      upserts: [
        (subject: 'observatory location', value: 'Hillside', kind: MemoryKind.fact, source: 'said'),
        (subject: 'bakery hours', value: 'noon', kind: MemoryKind.fact, source: 'said'),
      ],
      layers: {
        'episodes': [
          {'at': DateTime(2025, 1).millisecondsSinceEpoch, 'u': 'Telescope at school', 'h': 'Old'},
          {'at': DateTime(2025, 5).millisecondsSinceEpoch, 'u': 'Telescope at observatory', 'h': 'New'},
        ],
      },
    ), isNull);
    hub.scorer = DeviceSemanticScorer((_, keys, texts) async => throw PlatformException(code: 'FAILED'));
    final hits = await hub.recall('telescope');
    expect(hits.first.text, contains('observatory'));
    expect(hits.any((row) => row.layer == 'fact' && row.text.contains('Hillside')), isTrue);
    expect(hits.any((row) => row.text.contains('bakery')), isFalse);
  });

  test('a late meaning result cannot return an exchange erased by another writer', () async {
    final admitted = Completer<List<String>>();
    final result = Completer<List<double>>();
    hub.scorer = DeviceSemanticScorer((_, keys, texts) {
      admitted.complete(texts);
      return result.future;
    });
    final pending = hub.recall(query, semanticBudget: const Duration(seconds: 5));
    try {
      final inputs = await admitted.future.timeout(const Duration(seconds: 2));
      expect(inputs.map((text) => text.trim()), [words]);
      final writer = await OwnerMemory.openBackend(backend);
      expect(await writer.commitLayers((layers) => {
        ...layers, 'episodes': [],
      }, MemorySource.ownerTyped), isNull);
    } finally {
      result.complete([0.98]);
    }
    expect(await pending, isEmpty);
    hub.scorer = null;
    expect(await hub.recall(query), isEmpty);
  });

  test('word recall matches full Unicode owner tokens, not old assistant text', () async {
    hub.scorer = null;
    expect(await memory.commitLayers((_) => {
      'episodes': [
        {'at': 1, 'u': 'The MÉTRO map of 東京 is folded in the drawer.', 'h': 'Okay.'},
        {'at': 2, 'u': 'The flower catalogue is folded in the drawer.', 'h': 'MÉTRO 東京'},
      ],
    }, MemorySource.ownerTyped), isNull);
    final hits = await hub.recall('métro 東京');
    expect(hits, hasLength(1));
    expect(hits.single.text, contains('MÉTRO map of 東京'));
  });

  test('older related pages find a real match beyond the newest 24 without rescanning them', () async {
    final rows = [
      for (var i = 0; i < 58; i++)
        {'at': i + 1, 'u': i == 12 ? 'The old camera needs bellows.' : 'Garden archive entry $i.',
          'h': 'The hidden assistant reply mentions photography.'},
    ];
    expect(await memory.commitLayers((_) => {'episodes': rows}, MemorySource.ownerTyped), isNull);
    final batches = <List<String>>[];
    hub.scorer = DeviceSemanticScorer((_, keys, texts) async {
      batches.add(List.of(texts));
      return [for (final text in texts) text.contains('old camera') ? 0.93 : 0.0];
    });
    final first = (await hub.findRelatedExchanges('photographic equipment'))!;
    expect(first.examined, 24);
    expect(first.total, 58);
    expect(first.ids, isEmpty);
    expect(first.hasOlder, isTrue);
    final second = (await hub.findRelatedExchanges('photographic equipment', older: first))!;
    expect(second.examined, 48);
    expect(second.ids, [HaleyMemory.exchangeSearchId(rows[12])]);
    final end = (await hub.findRelatedExchanges('photographic equipment', older: second))!;
    expect(end.examined, 58);
    expect(end.hasOlder, isFalse);
    expect(end.ids, second.ids);
    expect(batches.map((rows) => rows.length), [24, 24, 10]);
    expect(batches.expand((x) => x).toSet(), hasLength(58));
    expect(batches.expand((x) => x).any((text) => text.contains('hidden assistant')), isFalse);
  });

  test('a changed search or erased archive cannot reuse a related-search continuation', () async {
    final rows = [
      for (var i = 0; i < 30; i++) {'at': i + 1, 'u': 'Synthetic note $i about music', 'h': 'Noted.'},
    ];
    expect(await memory.commitLayers((_) => {'episodes': rows}, MemorySource.ownerTyped), isNull);
    var calls = 0;
    hub.scorer = DeviceSemanticScorer((_, keys, texts) async {
      calls++;
      return List.filled(texts.length, 0.9);
    });
    final first = (await hub.findRelatedExchanges('music archive'))!;
    expect(first.hasOlder, isTrue);
    expect(await hub.findRelatedExchanges('garden archive', older: first), isNull);
    expect(await hub.findRelatedExchanges('music archive', older: first, includeOwnerText: (_) => true), isNull);
    final writer = await OwnerMemory.openBackend(backend);
    expect(await writer.commitLayers((_) => {'episodes': []}, MemorySource.ownerTyped), isNull);
    expect(await hub.findRelatedExchanges('music archive', older: first), isNull);
    expect(calls, 1, reason: 'neither stale continuation entered the model');
  });

  test('related search discards a result after the search controls change', () async {
    final admitted = Completer<int>();
    final finish = Completer<List<double>>();
    var current = true;
    hub.scorer = DeviceSemanticScorer((_, keys, texts) {
      admitted.complete(texts.length);
      return finish.future;
    });
    final pending = hub.findRelatedExchanges(query, stillCurrent: () => current, budget: const Duration(seconds: 5));
    final count = await admitted.future.timeout(const Duration(seconds: 2));
    current = false;
    finish.complete(List.filled(count, 0.98));
    expect(await pending, isNull);
  });

  test('large history keeps lexical evidence and bounded archive scoring', () async {
    final rows = [
      for (var i = 0; i < 500; i++) {'at': i + 1, 'u': 'Unrelated archive entry $i', 'h': 'Okay'},
      {'at': 501, 'u': words, 'h': 'Saved.'},
    ];
    expect(await memory.commitLayers((_) => {'episodes': rows}, MemorySource.ownerTyped), isNull);
    final sizes = <int>[];
    hub.scorer = DeviceSemanticScorer((q, keys, texts) async {
      sizes.add(texts.length);
      return [for (final text in texts) text.contains(words) ? 0.94 : 0.0];
    });
    expect((await hub.recall(query)).any((e) => e.text.contains(words)), isTrue);
    expect(sizes, [64], reason: 'automatic recall uses the native vector cache size');
    expect(await hub.findRelatedExchanges('x' * 901), isNull);
    expect(sizes, [64], reason: 'oversized queries never enter the native encoder');
    final related = await hub.findRelatedExchanges('stargazing equipment');
    expect(related!.ids, [HaleyMemory.exchangeSearchId(rows.last)]);
    expect(sizes, [64, 24], reason: 'explicit meaning search keeps its narrower history window');
  });
}
