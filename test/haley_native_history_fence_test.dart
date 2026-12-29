import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:private_agent/screens/settings/haley_memory_hub_sheet.dart';
import 'package:private_agent/services/haley_personality_growth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Checked extends FakeMemoryBackend implements CheckedMemoryBackend {
  int serial = 0;
  int checkedWrites = 0;
  Future<void> Function()? beforeCompare;

  String get stamp => serial.toRadixString(16).padLeft(64, '0');

  @override
  Future<BackendSnapshot> loadChecked() async {
    final state = await load();
    return BackendSnapshot(state.status, state.version, state.payload, stamp);
  }

  @override
  Future<BackendSnapshot> commit(int expected, String text) async {
    final next = await super.commit(expected, text);
    if (next.status == BackendStatus.ok) serial++;
    return next;
  }

  @override
  Future<BackendSnapshot> commitChecked(BackendSnapshot reviewed, String text) async {
    final hook = beforeCompare;
    beforeCompare = null;
    await hook?.call();
    if (reviewed.stamp != stamp || reviewed.version != version) {
      return BackendSnapshot(BackendStatus.conflict, version);
    }
    checkedWrites++;
    return commit(reviewed.version, text);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const a = '9674d190c6244f59b5b9bf39725b58fc';
  const b = 'e49047cd68384724b685054126476319';
  late _Checked backend;
  late OwnerMemory memory;
  final hub = HaleyMemory.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = _Checked();
    memory = await OwnerMemory.openBackend(backend);
    hub.useForTest(() async => memory);
    await hub.init();
  });
  tearDown(hub.resetForTest);

  test('ordinary completion and card teaching honor switches changed in another engine', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('haley_memory_switch_conversations', false);
    await prefs.setBool('haley_memory_switch_learn', false);
    expect(hub.isOn('conversations'), isTrue, reason: 'old engine cache');
    await hub.afterTurn('Please describe the synthetic blue fixture', 'It is blue.');
    expect(hub.episodes, isEmpty);
    expect(await hub.told('My favorite gemstone is amber'), isNull);
    expect(memory.live, isEmpty);
    await prefs.setBool('haley_memory_switch_conversations', true);
    await hub.afterTurn('Please describe the synthetic green fixture', 'It is green.');
    expect(hub.episodes.single['h'], 'It is green.');
    expect(hub.isOn('learn'), isFalse);
  });

  test('card teaching reads the saved learning switch before proposing a fact', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('haley_memory_switch_remember', false);
    expect(hub.isOn('remember'), isTrue);
    expect(await hub.told('My favorite gemstone is amber'), isNull);
    expect(memory.live, isEmpty);
  });

  test('turn storage off does not turn separately enabled learning off', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('haley_memory_switch_conversations', false);
    await hub.afterTurn('My favorite gemstone is amber', 'Okay.');
    expect(hub.episodes, isEmpty);
    expect(memory.live.any((e) => e.value == 'amber'), isTrue);
  });

  test('background extraction neither starts nor saves after opt-out elsewhere', () async {
    final saved = HaleyMemory.extractWith;
    addTearDown(() => HaleyMemory.extractWith = saved);
    await hub.afterTurn('I always bring a compass on walks', 'Good to know.');
    final prefs = await SharedPreferences.getInstance();
    var extractions = 0;
    HaleyMemory.extractWith = (_, words) async {
      extractions++;
      expect(words, contains('compass'));
      await prefs.setBool('haley_memory_switch_learn', false);
      return 'walking accessory = compass';
    };
    expect(await hub.extractNow(), 0);
    expect(extractions, 1);
    expect(memory.live, isEmpty);
    expect(await hub.extractNow(), 0);
    expect(extractions, 1);
  });

  test('success saves once through checked writer; a stale or foreign identity cannot write', () async {
    final fence = (await memory.observeHistoryWrite(a))!;
    await hub.recordEpisode('Fixture question', 'fixture answer', intakeId: b, historyFence: fence);
    expect(backend.checkedWrites, 0);
    expect(backend.payload, isNull);
    await hub.recordEpisode('Fixture question', 'fixture answer', intakeId: a, historyFence: fence);
    await hub.recordEpisode('Fixture question', 'fixture answer', intakeId: a, historyFence: fence);
    expect(backend.checkedWrites, 1);
    expect(hub.episodes, hasLength(1));
    expect(backend.payload, isNot(contains('fence')));
  });

  for (final phase in ['before write', 'under checked CAS']) {
    test('Forget wins $phase before the first delivery of a deferred reply', () async {
      await hub.recordEpisode('The fixture scarf is red', 'synthetic reply');
      final earlier = hub.episodes.single;
      final fence = (await memory.observeHistoryWrite(a))!;
      final other = await OwnerMemory.openBackend(backend);
      Future<void> forget() async => expect(await other.eraseReviewedEpisode(earlier), isNull);
      if (phase == 'before write') {
        await forget();
      } else {
        backend.beforeCompare = forget;
      }
      await hub.recordEpisode('The fixture scarf is red', 'late synthetic reply', intakeId: a, historyFence: fence);
      final reopened = await OwnerMemory.openBackend(backend);
      expect(reopened.layers['episodes'], isEmpty);
      expect(backend.checkedWrites, 0);
      expect(hub.lastHistoryError, contains('not saved'));
      expect(backend.payload, isNot(contains('fixture scarf')));
    });
  }

  test('native bridge archives one full reply, not a retry, a private question or a replaced turn', () async {
    const channel = 'com.local.haley/headless_turn';
    const codec = StandardMethodCodec();
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel(channel), (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel(channel), null);
      HaleyHeadlessTurn.cardUnlocked = false;
    });
    HaleyHeadlessTurn.serve();

    Future<void> platform(String method, Object args) async {
      await messenger.handlePlatformMessage(channel, codec.encodeMethodCall(MethodCall(method, args)),
        (bytes) { if (bytes != null) codec.decodeEnvelope(bytes); });
    }

    const first = {'turnId': a, 'words': 'Why do rainbows form?', 'by': 'ownerTyped'};
    const second = {'turnId': b, 'words': 'What makes an echo?', 'by': 'ownerVoice'};
    final answer = {...first, 'reply': 'Light bends and reflects in water droplets.'};
    await platform('unlocked', true);
    await platform('nativeHistoryComplete', answer);
    expect(backend.checkedWrites, 0, reason: 'No matching observation was made');
    await platform('nativeHistoryBegin', {...first, 'words': 'Where is my locker?'});
    await platform('nativeHistoryComplete', {...answer, 'words': 'Where is my locker?'});
    expect(backend.checkedWrites, 0, reason: 'Private recall is not a native conversation to archive');
    await platform('nativeHistoryBegin', first);
    await platform('nativeHistoryBegin', second);
    await platform('nativeHistoryComplete', answer);
    expect(backend.checkedWrites, 0, reason: 'A newer turn replaced that one');
    await platform('nativeHistoryBegin', first);
    await platform('nativeHistoryComplete', {...answer, 'words': 'Not what was observed'});
    expect(backend.checkedWrites, 0, reason: 'Observed and completed words must match');
    await platform('nativeHistoryBegin', first);
    await platform('nativeHistoryComplete', answer);
    await platform('nativeHistoryComplete', answer);
    expect(backend.checkedWrites, 1);
    final reopened = await OwnerMemory.openBackend(backend);
    expect((reopened.layers['episodes'] as List).single, containsPair('source', 'ownerTyped'));
    expect((reopened.layers['episodes'] as List).single, containsPair('h', answer['reply']));
    // A competing Dart reply with the same accepted intake wins the one write.
    await platform('nativeHistoryBegin', second);
    await hub.recordEpisode(second['words']!, 'Dart completed it first', intakeId: b);
    await platform('nativeHistoryComplete', {...second, 'reply': 'Do not record this twice'});
    expect(backend.checkedWrites, 1);
    expect(hub.episodes.where((e) => e['turnId'] == b).single['h'], 'Dart completed it first');
    await platform('nativeHistoryBegin', second);
    await platform('sessionEnded', '');
    await platform('nativeHistoryComplete', {...second, 'reply': 'A reply that came back after close'});
    expect(backend.checkedWrites, 1);
    await platform('nativeHistoryBegin', second);
    await platform('unlocked', false);
    await platform('unlocked', true);
    await platform('nativeHistoryComplete', {...second, 'reply': 'A reply after lock and reopen'});
    expect(backend.checkedWrites, 1);

    await platform('nativeHistoryBegin', second);
    // A different engine changed the saved switch without updating this hub.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('haley_memory_switch_conversations', false);
    await platform('nativeHistoryComplete', {...second, 'reply': 'Must not save while off'});
    expect(backend.checkedWrites, 1);
    await prefs.setBool('haley_memory_switch_conversations', true);
  });

  test('native everyday chat learns only from the saved owner words, and respects opt-out', () async {
    const channel = 'com.local.haley/headless_turn';
    const codec = StandardMethodCodec();
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel(channel), (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel(channel), null);
      HaleyHeadlessTurn.cardUnlocked = false;
    });
    final saved = HaleyMemory.extractWith;
    final delay = HaleyMemory.extractAfter;
    addTearDown(() {
      HaleyMemory.extractWith = saved;
      HaleyMemory.extractAfter = delay;
    });
    HaleyMemory.extractAfter = const Duration(hours: 1);
    HaleyHeadlessTurn.serve();
    Future<void> platform(String method, Object args) async {
      await messenger.handlePlatformMessage(channel, codec.encodeMethodCall(MethodCall(method, args)),
        (bytes) { if (bytes != null) codec.decodeEnvelope(bytes); });
    }
    await platform('unlocked', true);
    const first = {'turnId': a, 'words': 'I spend weekends painting watercolor landscapes', 'by': 'ownerVoice'};
    await platform('nativeHistoryBegin', first);
    await platform('nativeHistoryComplete', {...first, 'reply': 'I think you also own a purple sailboat.'});
    expect(memory.layers['pendingLearning'], [a]);
    String? asked;
    HaleyMemory.extractWith = (_, words) async {
      asked = words;
      return 'weekend hobby = watercolor landscapes\nboat = purple sailboat';
    };
    expect(await hub.extractNow(), 1);
    expect(asked, contains(first['words']));
    expect(asked, isNot(contains('purple sailboat')));
    final fact = memory.live.single;
    expect(fact.value, 'watercolor landscapes');
    expect(fact.evidence?.turnId, a);

    const second = {'turnId': b, 'words': 'I hike trails with my family every Sunday', 'by': 'ownerVoice'};
    await platform('nativeHistoryBegin', second);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('haley_memory_switch_learn', false);
    await platform('nativeHistoryComplete', {...second, 'reply': 'Nice.'});
    expect(hub.episodes.last['turnId'], b);
    expect(memory.layers['pendingLearning'], isEmpty);
    expect(memory.live, hasLength(1));
  });

  test('turning history off and back on does not save the old answer', () async {
    final pending = (await memory.observeHistoryWrite(a))!;
    await hub.setOn('conversations', false);
    await hub.setOn('conversations', true);
    await hub.recordEpisode('Old fixture question', 'deferred answer', intakeId: a, historyFence: pending);
    expect(backend.checkedWrites, 0);
    expect(hub.episodes, isEmpty);
    final current = (await memory.observeHistoryWrite(b))!;
    await hub.recordEpisode('New fixture question', 'new answer', intakeId: b, historyFence: current);
    expect(backend.checkedWrites, 1);
    expect(hub.episodes.single['h'], 'new answer');
  });

  test('reviewed day range is atomic; adjacent history, facts and stale restore stay separate', () async {
    final date = DateTime(2025, 12, 17);
    final until = DateTime(2025, 12, 18);
    final start = date.millisecondsSinceEpoch;
    final end = until.millisecondsSinceEpoch;
    Map<String, Object> row(int at, String name) => {'at': at, 'u': name, 'h': 'reply $name'};
    Map<String, Object> summary(int at, String name) =>
      {'at': at, 'day': DateTime.fromMillisecondsSinceEpoch(at).toIso8601String().split('T').first, 'first': name, 'n': 1, 'topics': 'summary $name'};
    final before = row(start - 1, 'Previous date');
    final first = row(start, 'Selected midnight');
    final last = row(end - 1, 'Selected final minute');
    final after = row(end, 'Following date');
    final selectedSummary = summary(start + 5, 'Selected archive summary');
    final otherSummary = summary(end, 'Following day archive');
    await hub.put('fixture shelf', 'blue', MemoryKind.fact);
    await memory.commitLayers((_) => {
      'episodes': [before, first, last, after],
      'summaries': [selectedSummary, otherSummary],
      'tidyUndo': [{'entries': [], 'episodes': [before, first, last, after],
        'summaries': [selectedSummary, otherSummary]}],
    }, MemorySource.ownerTyped);
    final old = backend.payload!;
    final reviewed = (await hub.reviewHistoryRange(date, until))!;
    expect(reviewed.exchangeCount, 2);
    expect(reviewed.summaryCount, 1);
    expect(await hub.forgetHistoryRange(reviewed), isNull);
    expect(backend.checkedWrites, 1);
    expect(hub.episodes, [before, after]);
    expect(hub.summaries, [otherSummary]);
    expect(memory.live.single.value, 'blue');
    expect((memory.layers['tidyUndo'] as List).single['episodes'], [before, after]);
    expect((memory.layers['tidyUndo'] as List).single['summaries'], [otherSummary]);
    expect(await hub.forgetHistoryRange(reviewed), contains('Nothing was deleted'));
    final guarded = await OwnerMemory.carryErasures(old, backend.payload);
    final reopened = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = guarded..version = 1);
    expect(reopened.layers['episodes'], [before, after]);
    expect(reopened.layers['summaries'], [otherSummary]);
  });

  test('erasing a folded date cannot resurrect its exchanges through Undo or an older snapshot', () async {
    final from = DateTime(2025, 12, 17), until = DateTime(2025, 12, 18);
    final at = from.millisecondsSinceEpoch;
    final unrelated = {'at': until.millisecondsSinceEpoch, 'u': 'Keep the adjacent exchange', 'h': 'Adjacent reply'};
    final first = {'at': at, 'u': 'First folded fixture', 'h': 'First private reply'};
    final second = {'at': at + 10, 'u': 'Second folded fixture', 'h': 'Second private reply'};
    await memory.commitLayers((_) => {'episodes': [first, second, unrelated]}, MemorySource.ownerTyped);
    final plan = await hub.planTidy(keepDays: 1);
    expect(plan.summarise, 3);
    expect(await hub.applyTidy(plan, keepDays: 1), isNull);
    expect(hub.episodes, isEmpty);
    expect(hub.summaries, hasLength(2));
    final older = backend.payload!;

    final review = (await hub.reviewHistoryRange(from, until))!;
    expect(await hub.forgetHistoryRange(review), isNull);
    expect(await hub.undoTidy(), startsWith('Done.'));
    expect(hub.episodes, [unrelated], reason: 'Undo must not recover covered full exchanges.');
    expect(review.exchangeCount, 2);
    expect(review.summaryCount, 1);

    final guarded = await OwnerMemory.carryErasures(older, backend.payload);
    final restored = await OwnerMemory.openBackend(FakeMemoryBackend()..payload = guarded..version = 1);
    expect((restored.layers['tidyUndo'] as List).single['episodes'], [unrelated]);
    expect(restored.layers['summaries'], hasLength(1));
  });

  test('Undo Tidy restores full exchanges without leaving duplicate summaries', () async {
    final day = DateTime(2025, 12, 17);
    final at = day.millisecondsSinceEpoch;
    final exchange = {'at': at + 1, 'u': 'Synthetic transit timetable', 'h': 'The timetable reply'};
    final existing = {'at': at, 'day': '2025-12-17', 'n': 1,
      'first': 'Earlier unrelated note from the same day', 'topics': 'existing archive'};
    await memory.commitLayers((_) => {'episodes': [exchange], 'summaries': [existing]}, MemorySource.ownerTyped);
    final plan = await hub.planTidy(keepDays: 1);
    expect(await hub.applyTidy(plan, keepDays: 1), isNull);
    expect(hub.summaries, hasLength(2));
    expect(hub.episodes, isEmpty);
    expect(await hub.undoTidy(), startsWith('Done.'));
    expect(hub.episodes, [exchange]);
    expect(hub.summaries, [existing], reason: 'Only the derived summary from this tidy should be removed.');
  });

  test('Tidy with an already-present identical summary keeps that summary through Undo', () async {
    final day = DateTime(2025, 12, 17);
    final at = day.millisecondsSinceEpoch;
    final exchange = {'at': at, 'u': 'zxq testmark', 'h': 'Synthetic reply'};
    final existing = {'at': at, 'day': 'Dec 17', 'n': 1,
      'first': 'zxq testmark', 'topics': 'other things'};
    await memory.commitLayers((_) => {'episodes': [exchange], 'summaries': [existing]}, MemorySource.ownerTyped);
    final plan = await hub.planTidy(keepDays: 1);
    expect(await hub.applyTidy(plan, keepDays: 1), isNull);
    expect(hub.summaries, [existing]);
    expect(await hub.undoTidy(), startsWith('Done.'));
    expect(hub.summaries, [existing]);
    expect(hub.episodes, [exchange]);
  });

  test('reviewed Tidy cannot change conversations after a same-numbered store replacement', () async {
    final yesterday = DateTime(2025, 12, 17).millisecondsSinceEpoch;
    final old = {'at': yesterday, 'u': 'Reviewed old tidy fixture', 'h': 'Original reply'};
    final replacement = {'at': yesterday + 1, 'u': 'Replacement store exchange', 'h': 'Must remain in full'};
    await memory.commitLayers((_) => {'episodes': [old]}, MemorySource.ownerTyped);
    final plan = await hub.planTidy(keepDays: 1);
    expect(plan.summarise, 1);
    final revision = backend.version;
    final mirror = await OwnerMemory.openBackend(backend);
    await mirror.commitLayers((_) => {'episodes': [replacement]}, MemorySource.ownerTyped);
    // A racing restore can replace the sealed source while reusing a version.
    backend.version = revision;
    final untouched = backend.payload;

    final answer = await hub.applyTidy(plan, keepDays: 1);
    expect(backend.payload, untouched, reason: 'The replacement store must not be overwritten by stale content.');
    expect(answer, contains('changed'));
    final current = await OwnerMemory.openBackend(backend);
    expect(current.layers['episodes'], [replacement]);
    expect(current.layers['summaries'], isNull);
  });

  test('a store replaced just before the checked Undo cannot get the old history back', () async {
    final at = DateTime(2025, 12, 17).millisecondsSinceEpoch;
    final old = {'at': at, 'u': 'Original folded fixture', 'h': 'Must stay gone'};
    final next = {'at': at + 1, 'u': 'Newer replacement fixture', 'h': 'Do not replace'};
    await memory.commitLayers((_) => {'episodes': [old]}, MemorySource.ownerTyped);
    final plan = await hub.planTidy(keepDays: 1);
    expect(await hub.applyTidy(plan, keepDays: 1), isNull);
    String? target;
    backend.beforeCompare = () async {
      final version = backend.version;
      final replacement = await OwnerMemory.openBackend(backend);
      await replacement.commitLayers((_) => {'episodes': [next]}, MemorySource.ownerTyped);
      backend.version = version;
      target = backend.payload;
    };
    final r = await hub.undoTidy();
    expect(target, isNotNull, reason: 'Undo must use the checked native writer.');
    expect(backend.payload, target);
    expect(r, contains('changed'));
    final reopened = await OwnerMemory.openBackend(backend);
    expect(reopened.layers['episodes'], [next]);
  });

  for (final phase in ['before commit', 'same-version replacement', 'while locked']) {
    test('date range requires a fresh review after $phase', () async {
      final date = DateTime(2025, 12, 17), until = DateTime(2025, 12, 18);
      await memory.commitLayers((_) => {'episodes': [
        {'at': date.millisecondsSinceEpoch, 'u': 'Reviewed fixture', 'h': 'reply'},
      ]}, MemorySource.ownerTyped);
      final reviewed = (await hub.reviewHistoryRange(date, until))!;
      if (phase == 'same-version replacement') {
        backend.serial++;
      } else if (phase == 'before commit') {
        backend.beforeCompare = () async {
          await backend.commit(backend.version, backend.payload!);
        };
      }
      final result = await runZoned(() => hub.forgetHistoryRange(reviewed),
          zoneValues: {HaleyExperience.lockedZoneKey: () => phase == 'while locked'});
      expect(result, contains(phase == 'while locked' ? 'nothing changed' : 'Nothing was deleted'));
      expect(backend.payload, contains('Reviewed fixture'));
      expect(backend.checkedWrites, 0);
    });
  }

  test('a concurrent replacement with the same date and count requires review again', () async {
    final start = DateTime(2025, 12, 17);
    final end = DateTime(2025, 12, 18);
    final at = start.millisecondsSinceEpoch;
    final first = {'at': at, 'u': 'First synthetic exchange', 'h': 'first'};
    final replaced = {'at': at, 'u': 'Second synthetic exchange', 'h': 'second'};
    final unseen = {'at': at, 'u': 'New unseen exchange', 'h': 'different'};
    await memory.commitLayers((_) => {'episodes': [first, replaced]}, MemorySource.ownerTyped);
    final reviewed = (await hub.reviewHistoryRange(start, end))!;
    expect(reviewed.exchangeCount, 2);
    final other = await OwnerMemory.openBackend(backend);
    await other.commitLayers((_) => {'episodes': [first, unseen]}, MemorySource.ownerTyped);
    expect(await hub.forgetHistoryRange(reviewed), contains('Nothing was deleted'));
    await memory.refresh();
    expect(hub.episodes, [first, unseen]);
    expect(backend.checkedWrites, 0);
  });

  testWidgets('History date-range UI reviews all rows, cancels, and confirms once', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 1150));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    HaleyPersonalityGrowth.instance.useMemoryForTest(hub.memory);
    final day = DateTime(2026, 1, 12), next = DateTime(2026, 1, 13);
    final from = day.millisecondsSinceEpoch;
    await memory.commitLayers((_) => {
      'episodes': [
        for (var i = 0; i < 32; i++) {'at': from + i, 'u': 'Selected $i', 'h': 'Synthetic reply'},
        {'at': next.millisecondsSinceEpoch, 'u': 'Next day', 'h': 'Other reply'},
      ],
      'summaries': [{'at': from, 'day': '2026-01-12', 'first': 'Older same-day turn', 'n': 1, 'topics': 'Synthetic summary'}],
    }, MemorySource.ownerTyped);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HaleyMemoryHubSheet())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dates'));
    await tester.pumpAndSettle();
    Navigator.pop(tester.element(find.byType(DateRangePickerDialog)), DateTimeRange(start: day, end: day));
    await tester.pumpAndSettle();
    final erase = find.text('Delete history for these dates');
    await tester.ensureVisible(erase);
    await tester.tap(erase);
    await tester.pumpAndSettle();
    expect(find.textContaining('32 saved conversations and 1 day summary'), findsOneWidget);
    expect(backend.checkedWrites, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(hub.episodes, hasLength(33));
    await tester.tap(erase);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete history'));
    await tester.pumpAndSettle();
    expect(backend.checkedWrites, 1);
    expect(hub.episodes.single['u'], 'Next day');
    expect(hub.summaries, isEmpty);
    expect(tester.takeException(), isNull);
  });

  test('same numerical version with a new store stamp is rejected', () async {
    await hub.recordEpisode('Original synthetic text', 'ok');
    final fence = (await memory.observeHistoryWrite(a))!;
    backend.payload = jsonEncode({'schema': 2, 'floor': 0, 'entries': []});
    backend.serial++; // recreated/reset file, version intentionally reused
    await hub.recordEpisode('Original synthetic text', 'late', intakeId: a, historyFence: fence);
    expect(backend.checkedWrites, 0);
    expect(backend.payload, isNot(contains('Original synthetic')));
  });

  test('closed panel suppresses the write and cannot acquire another fence while locked', () async {
    var closed = false;
    await runZoned(() async {
      final fence = (await memory.observeHistoryWrite(a))!;
      closed = true;
      await hub.recordEpisode('Fixture question', 'cancelled answer', intakeId: a, historyFence: fence);
      expect(await memory.observeHistoryWrite(b), isNull);
    }, zoneValues: {HaleyExperience.lockedZoneKey: () => closed});
    expect(backend.checkedWrites, 0);
    expect(backend.payload, isNull);
  });
}
