import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_circle.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_knowledge.dart';
import 'package:private_agent/services/haley_live_camera.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

final class _SelectedScreen implements LiveCameraEngine {
  @override
  Future<Map<String, Object?>> call(String method, [Map<String, Object?> args = const {}]) async {
    return switch (method) {
      'readText' => {'ok': true, 'status': 'OK', 'text': 'rose quill'},
      'frame' => {'ok': true, 'status': 'OK', 'image': Uint8List(8)},
      _ => {'ok': true, 'status': 'OK'},
    };
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const title = 'Rose Quill private fixture';
  for (final compound in [false, true]) {
    test('Circle keeps an on-phone result out of app task history (multi-step: $compound)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final web = <String>[];
      final local = <String>[];
      haleyCircleForTest = HaleyCircle(
        engine: _SelectedScreen(),
        vision: (_, __) async => 'Fictional vision response.',
        local: (query) async {
          local.add(query);
          return const [KnowledgeHit(title, 'Test shelf', 'document', 'rose quill', null)];
        },
        web: (query) async {
          web.add(query);
          return 'Fake web answer';
        },
        online: () => true,
      )..open = true;
      addTearDown(() => haleyCircleForTest = null);
      await h.screen(
        compound ? 'brain dump: look this up; what time is it' : 'look this up',
        before: () async {
          if (!compound) HaleyRuns.instance.begin('Unrelated test job', ['Background fixture']).show();
        },
      );
      final rows = HaleyRuns.instance.runs;
      final prefs = await SharedPreferences.getInstance();
      final expected = compound ? 'what time is it' : 'Background fixture';
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains(expected) == true &&
            (!compound || saved?.contains('"state":"done"') == true)) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains(expected));
      expect(saved, isNot(contains(title)));
      expect(rows.map((r) => r.toJson()).toString(), isNot(contains(title)));
      expect(web, isEmpty);
      if (compound) {
        final run = rows.firstWhere((r) => r.steps.length == 2);
        expect(run.steps.map((s) => s.state), [RunState.failed, RunState.done]);
        expect(h.spoken, isNot(contains(title)));
        expect(local, isEmpty);
      } else {
        expect(h.spoken, contains(title));
        expect(local, ['rose quill']);
        expect(rows.single.steps.single.text, 'Background fixture');
      }
    });
  }

  test('wake queue declines the Circle lookup before reading its selected content', () async {
    await HaleyBothWays.start(binding, standIn: false);
    final oldUnlock = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    final local = <String>[];
    haleyCircleForTest = HaleyCircle(
      engine: _SelectedScreen(),
      local: (query) async {
        local.add(query);
        return const [KnowledgeHit(title, 'Test shelf', 'document', 'rose quill', null)];
      },
      online: () => false,
    )..open = true;
    addTearDown(() {
      haleyCircleForTest = null;
      HaleyHeadlessTurn.cardUnlocked = oldUnlock;
    });
    final turn = HaleyHeadlessTurn(
      now: () => '3:12 PM',
      documentReply: (_) async => null,
      documentGoal: (_) async => null,
    );
    final out = await turn.dispatchFromHome('brain dump: look this up; what time is it');
    expect(out['handled'], isTrue);
    final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
    for (var i = 0; !run.over && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(run.steps.map((s) => s.state), [RunState.failed, RunState.done]);
    expect(run.steps.last.note, 'It is 3:12 PM.');
    expect(local, isEmpty);
  });
}

