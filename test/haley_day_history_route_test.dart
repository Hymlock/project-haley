import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Uses the existing platform mock to interleave a synthetic consent read.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/owner_memory.dart';

import 'support/haley_both_ways.dart';

class _DuringRecallRead extends InMemorySharedPreferencesStore {
  _DuringRecallRead(super.data) : super.withData();
  Future<void> Function()? beforeSecond;
  int reads = 0;

  @override
  Future<Map<String, Object>> getAllWithParameters(GetAllParameters parameters) async {
    if (++reads == 2) await beforeSecond?.call();
    return super.getAllWithParameters(parameters);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('a date recap cannot deliver an exchange deleted by another engine before presentation', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakeMemoryBackend();
    final app = await OwnerMemory.openBackend(backend);
    final now = DateTime(2026, 12, 16, 21);
    final stale = {'at': DateTime(2026, 12, 16, 9).millisecondsSinceEpoch,
      'u': 'Erased synthetic exchange from another engine', 'h': 'Synthetic reply'};
    expect(await app.commitLayers((_) => {'episodes': [stale]}, MemorySource.ownerTyped), isNull);
    final other = await OwnerMemory.openBackend(backend);
    final hub = HaleyMemory.instance;
    hub.useForTest(() async => app, clock: () => now);
    await hub.init();
    addTearDown(() => hub.useForTest(() async => null));
    final previous = SharedPreferencesStorePlatform.instance;
    final prefs = _DuringRecallRead(await previous.getAll());
    SharedPreferencesStorePlatform.instance = prefs;
    addTearDown(() => SharedPreferencesStorePlatform.instance = previous);
    var erased = false;
    prefs.beforeSecond = () async {
      expect(await other.eraseReviewedEpisode(stale), isNull);
      erased = true;
    };
    final answer = await hub.answerDayHistory('what did we talk about today', active: () => true);
    expect(erased, isTrue, reason: 'The erase must land after the recap selection.');
    expect(answer, isNot(contains('Erased synthetic exchange')));
    expect(answer, contains('history changed'));
    expect(await hub.answerDayHistory('what did we talk about today', active: () => true),
        contains('no saved conversations'));
  });

  test('morning and overnight recall use distinct local-hour windows and no model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final memory = await OwnerMemory.openBackend(FakeMemoryBackend());
    final now = DateTime(2026, 12, 16, 21);
    Map<String, Object> row(DateTime date, String question) =>
        {'at': date.millisecondsSinceEpoch, 'u': question, 'h': 'Synthetic reply'};
    expect(await memory.commitLayers((_) => {'episodes': [
      row(DateTime(2026, 12, 15, 16), 'Yesterday afternoon fixture'),
      row(DateTime(2026, 12, 15, 19), 'Yesterday night fixture'),
      row(DateTime(2026, 12, 16, 3), 'After midnight fixture'),
      row(DateTime(2026, 12, 16, 9), 'Morning fixture'),
      row(DateTime(2026, 12, 16, 12), 'Noon boundary fixture'),
      row(DateTime(2026, 12, 16, 16), 'Afternoon fixture'),
    ]}, MemorySource.ownerTyped), isNull);
    final hub = HaleyMemory.instance;
    hub.useForTest(() async => memory, clock: () => now);
    addTearDown(() => hub.useForTest(() async => null));

    const morning = 'what did we talk about this morning';
    const night = 'what did we talk about last night';
    final gathered = (await hub.recall(morning)).map((r) => r.text).join(' ');
    expect(gathered, contains('Morning fixture'));
    expect(gathered, isNot(contains('Afternoon fixture')));
    expect(gathered, isNot(contains('Noon boundary fixture')));
    for (final run in [h.screen, h.card]) {
      await run(morning);
      expect(h.spoken, contains('Morning fixture'));
      expect(h.spoken, isNot(contains('Afternoon fixture')));
      expect(h.asked, isEmpty);
      await run(night);
      expect(h.spoken, contains('Yesterday night fixture'));
      expect(h.spoken, contains('After midnight fixture'));
      expect(h.spoken, isNot(contains('Yesterday afternoon')));
      expect(h.spoken, isNot(contains('Morning fixture')));
      expect(h.asked, isEmpty);
    }

    expect(await memory.commitLayers((_) => {
      'episodes': [],
      'summaries': [{'at': DateTime(2026, 12, 16, 8).millisecondsSinceEpoch, 'topics': 'Unbounded full-day topic'}],
    }, MemorySource.ownerTyped), isNull);
    await h.card(morning);
    expect(h.spoken, contains('full-day summary'));
    expect(h.spoken, isNot(contains('Unbounded full-day topic')));
  });

  test('an exact named or ISO date stays local on app and wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final memory = await OwnerMemory.openBackend(FakeMemoryBackend());
    final now = DateTime(2026, 12, 16, 21);
    Map<String, Object> row(int day, String question) => {
      'at': DateTime(2026, 5, day, 14).millisecondsSinceEpoch,
      'u': question,
      'h': 'Synthetic reply',
    };
    expect(await memory.commitLayers((_) => {'episodes': [
      row(3, 'A cedar shelf'),
      row(4, 'A folding stool'),
    ]}, MemorySource.ownerTyped), isNull);
    final hub = HaleyMemory.instance;
    hub.useForTest(() async => memory, clock: () => now);
    addTearDown(() => hub.useForTest(() async => null));

    for (final run in [h.screen, h.card]) {
      for (final date in ['May 3, 2026', '2026-05-03', '3rd of May 2026']) {
        await run('What did we discuss on $date?');
        expect(h.spoken, contains('A cedar shelf'));
        expect(h.spoken, isNot(contains('A folding stool')));
        expect(h.asked, isEmpty);
      }
      await run('What did we discuss on 2026-02-30?');
      expect(h.spoken, contains('date is not valid'));
      expect(h.asked, isEmpty);
    }
    await h.card('What did we discuss on May 3, 2026?');
    expect(h.result['privateRead'], isTrue);
    await h.card('What did we discuss on May 3, 2026?', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.spoken, isNot(contains('A cedar shelf')));
    expect(HaleyMemory.wantsDayHistory('What did we discuss about lamps on May 3?'), isFalse);
    expect(HaleyMemory.wantsDayHistory('What did we discuss about lamps?'), isFalse);
  });

  test('yesterday is grounded in local-day exchanges on app and wake, with no model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final memory = await OwnerMemory.openBackend(FakeMemoryBackend());
    final now = DateTime(2026, 12, 16, 21);
    final before = DateTime(2026, 12, 15);
    final today = DateTime(2026, 12, 16);
    expect(await memory.commitLayers((_) => {'episodes': [
      {'at': before.millisecondsSinceEpoch - 1, 'u': 'Too early sample', 'h': 'A reply'},
      {'at': before.millisecondsSinceEpoch, 'u': 'Blue planter design', 'h': 'Synthetic response'},
      {'at': today.millisecondsSinceEpoch - 1, 'u': 'Synthetic password 000000', 'h': 'Private test text'},
      {'at': today.millisecondsSinceEpoch, 'u': 'Too late sample', 'h': 'A reply'},
    ]}, MemorySource.ownerTyped), isNull);
    HaleyMemory.instance.useForTest(() async => memory, clock: () => now);
    addTearDown(() => HaleyMemory.instance.useForTest(() async => null));
    const words = 'what did we talk about yesterday';
    for (final run in [h.screen, h.card]) {
      await run(words);
      expect(h.spoken, contains('2 saved exchanges for yesterday'));
      expect(h.spoken, contains('Blue planter design'));
      expect(h.spoken, isNot(contains('Too early')));
      expect(h.spoken, isNot(contains('Too late')));
      expect(h.spoken, isNot(contains('000000')));
      expect(h.asked, isEmpty);
    }
    expect(h.result['privateRead'], true);
    for (final date in ['December 15th, 2026', '15 December 2026', '2026-12-15']) {
      for (final run in [h.screen, h.card]) {
        await run('what did we talk about on $date?');
        expect(h.spoken, contains('Blue planter design'), reason: date);
        expect(h.spoken, isNot(contains('Too late')));
        expect(h.spoken, isNot(contains('000000')));
        expect(h.asked, isEmpty);
      }
      expect(h.result['privateRead'], true);
    }
    expect(HaleyMemory.wantsDayHistory('what did we discuss on December 15 about work?'), isFalse);
    await h.card('what did we discuss on February 30th, 2026?');
    expect(h.spoken, contains('not valid'));
    expect(h.asked, isEmpty);
    await h.card('what did we discuss on December 15th, 2026?', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.spoken, isNot(contains('Blue planter')));
    await h.card(words, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.spoken, isNot(contains('Blue planter')));
    expect(await memory.commitLayers((_) => {
      'episodes': [],
      'summaries': [{'at': before.millisecondsSinceEpoch, 'topics': 'gardening'}],
    }, MemorySource.ownerTyped), isNull);
    await h.card(words);
    expect(h.spoken, contains('a saved summary, not the full exchanges'));
    expect(h.spoken, contains('gardening'));
    expect(h.asked, isEmpty);
  });
}
