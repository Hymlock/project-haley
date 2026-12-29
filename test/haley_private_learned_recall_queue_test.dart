import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_memory.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/owner_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const value = 'copper snow';
  const query = 'what is my qa violet binder';

  for (final compound in [false, true]) {
    test('private learned recall never enters task history (multi-step: $compound)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final memory = await OwnerMemory.openBackend(FakeMemoryBackend());
      final hub = HaleyMemory.instance;
      final oldExtract = HaleyMemory.extractAfter;
      HaleyMemory.extractAfter = const Duration(hours: 1);
      hub.useForTest(() async => memory);
      addTearDown(() {
        hub.useForTest(() async => null);
        HaleyMemory.extractAfter = oldExtract;
      });
      await hub.init();
      await hub.afterTurn('My QA violet binder is $value', 'Okay.');
      expect(memory.live.singleWhere((e) => e.subject == 'qa violet binder').source, 'noticed');
      await h.screen(
        compound ? 'brain dump: $query; what time is it' : query,
        before: () async {
          HaleyRuns.instance.begin('Unrelated synthetic task', ['Background fixture']).show();
        },
      );
      final runs = HaleyRuns.instance.runs;
      if (!compound) expect(h.spoken, contains(value), reason: 'standalone answer belongs on the private screen');
      final prefs = await SharedPreferences.getInstance();
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains('Background fixture') == true &&
            (runs.length == 1 || saved?.contains('"state":"done"') == true)) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains('Background fixture'));
      expect(saved, isNot(contains(value)));
      expect(runs.where((r) => r.shown).map((r) => r.toJson()).toString(),
          isNot(contains(value)));
      if (compound) {
        final multi = runs.firstWhere((r) => r.steps.length == 2);
        expect(multi.steps.map((step) => step.state), [RunState.failed, RunState.done]);
        expect(multi.steps.first.note, contains('Ask for this step on its own.'));
        expect(saved, isNot(contains(query)));
        expect(h.spoken, isNot(contains(value)));
      }
    });
  }

  test('wake queue keeps a private learned fact out of its results and saved rows', () async {
    await HaleyBothWays.start(binding, standIn: false);
    final memory = await OwnerMemory.openBackend(FakeMemoryBackend());
    final hub = HaleyMemory.instance;
    final oldExtract = HaleyMemory.extractAfter;
    final oldUnlock = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    HaleyMemory.extractAfter = const Duration(hours: 1);
    hub.useForTest(() async => memory);
    addTearDown(() {
      hub.useForTest(() async => null);
      HaleyHeadlessTurn.cardUnlocked = oldUnlock;
      HaleyMemory.extractAfter = oldExtract;
    });
    await hub.init();
    await hub.afterTurn('My QA violet binder is $value', 'Okay.');
    final events = <Map<String, Object?>>[];
    final turn = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      documentReply: (_) async => null,
      documentGoal: (_) async => null,
      announce: events.add,
    );
    final out = await turn.dispatchFromHome('brain dump: $query; what time is it');
    expect(out['handled'], isTrue);
    final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
    for (var i = 0; !run.over && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(run.over, isTrue);
    expect(run.steps.map((step) => step.state), [RunState.failed, RunState.done]);
    expect(run.steps.first.note, contains('Ask for this step on its own.'));
    expect(run.steps.last.note, 'It is 3:12 PM.');
    final prefs = await SharedPreferences.getInstance();
    String? saved;
    for (var i = 0; i < 100; i++) {
      await prefs.reload();
      saved = prefs.getString('haley_runs_v1');
      if (saved?.contains('3:12 PM') == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(saved, contains('3:12 PM'));
    expect(saved, isNot(contains(value)));
    expect(saved, isNot(contains(query)));
    expect(run.toJson().toString(), isNot(contains(value)));
    expect(run.toJson().toString(), isNot(contains(query)));
    expect(events.toString(), isNot(contains(value)));
    expect(out.toString(), isNot(contains(value)));
  });
}

