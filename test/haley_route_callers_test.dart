import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:private_agent/services/macro_recorder_service.dart';
import 'package:private_agent/services/skill_memory_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

// What the callers of the skill, macro and goal-loop code rely on today. These were written
// before the backend-route work and must keep passing through it: stored data keeps loading,
// a saved planner skill replays as before, a goal with screen control off or a document goal
// never taps, and a demonstration keeps its shared note for the other engine.

const _screen = MethodChannel('com.privateagent/accessibility');

/// The screen-control channel as a pretend phone: every action is noted and answers [ok].
List<String> _fakeScreen({bool enabled = true, bool Function(String method)? ok}) {
  final calls = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_screen, (call) async {
    final key = call.method == 'pressKey' ? ' ${call.arguments is Map ? (call.arguments as Map)['key'] : call.arguments}' : '';
    calls.add('${call.method}$key');
    return switch (call.method) {
      'isServiceEnabled' => enabled,
      'dumpScreen' => const <Object?>[],
      'isMacroRecording' => false,
      'startMacroRecording' => true,
      'stopMacroRecording' => const <Object?>[],
      'frontPackage' => 'com.launcher',
      'homePackages' => const ['com.launcher'],
      _ => ok?.call('${call.method}$key') ?? true,
    };
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_screen, null));
  return calls;
}

const _legacyPlannerSkills = [
  {
    'id': 'old-1',
    'goal': 'Go back twice.',
    'steps': [
      {'action': 'press_back', 'params': <String, Object?>{}, 'reasoning': 'r', 'is_complete': false},
      {'action': 'press_back', 'params': <String, Object?>{}, 'reasoning': 'r', 'is_complete': false},
    ],
    'successCount': 2,
    'lastUsedAt': '2026-12-01T10:00:00.000',
    'createdAt': '2026-11-30T10:00:00.000',
  },
  {
    'id': 'old-2',
    'goal': 'open the gallery',
    'steps': [
      {'action': 'open_app', 'params': {'app': 'Gallery'}, 'reasoning': '', 'is_complete': false},
    ],
    'successCount': '1',
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('stored data keeps loading', () {
    test('planner skills saved by earlier builds load, list, match by their goal and delete', () async {
      SharedPreferences.setMockInitialValues({'skill_memory_v1': jsonEncode(_legacyPlannerSkills)});
      final store = SkillMemoryService.instance;
      final all = await store.all();
      expect([for (final s in all) s.id], ['old-1', 'old-2']);
      expect(all.first.steps.map((s) => s.action), [TaskStep.actionPressBack, TaskStep.actionPressBack]);
      expect(all.first.successCount, 2);
      expect(all[1].successCount, 1);

      // The same words, however they were punctuated or capitalised, are the same goal.
      expect((await store.findMatch('go back twice'))?.id, 'old-1');
      expect((await store.findMatch('GO BACK TWICE!'))?.id, 'old-1');
      expect(await store.findMatch('something else entirely'), isNull);

      // What is written back is still readable as the same list.
      await store.markReplayOutcome('old-1', success: true);
      final raw = jsonDecode((await SharedPreferences.getInstance()).getString('skill_memory_v1')!) as List;
      expect(raw.length, 2);
      expect((raw.first as Map)['successCount'], 3);
      expect((raw.first as Map).keys, containsAll(['id', 'goal', 'steps', 'successCount', 'lastUsedAt', 'createdAt']));

      await store.delete('old-2');
      expect([for (final s in await store.all()) s.id], ['old-1']);
    });

    test('saving the same goal again refreshes it instead of adding a second one', () async {
      final store = SkillMemoryService.instance;
      await store.clear();
      const step = TaskStep(action: TaskStep.actionPressHome);
      final first = await store.saveOrUpdate('Open the thing', [step, const TaskStep(action: TaskStep.actionDone)]);
      expect(first.steps.map((s) => s.action), [TaskStep.actionPressHome], reason: 'the closing done step is not kept');
      final again = await store.saveOrUpdate('open the thing.', [step, step]);
      expect(again.id, first.id);
      expect((await store.all()).length, 1);
      await store.clear();
    });

    test('taught skills saved by earlier builds load with every act, way and count', () async {
      final old = [
        {
          'id': 't1', 'name': 'play {item} in VLC', 'sayings': ['put on {item}'], 'blanks': {'item': 'Blue Train'},
          'acts': [
            {'kind': 'play_media', 'params': {'package': 'org.videolan.vlc', 'query': '{item}', 'shown': 'Blue Train'}, 'ways': ['screen', 'direct', 'shell'], 'lastWay': 'screen'},
            {'kind': 'setting', 'params': {'name': 'brightness', 'value': 0.4}, 'ways': ['direct', 'shell', 'screen']},
            {'kind': 'screen', 'params': {'package': 'a.b', 'steps': [{'action': 'click_text', 'text': 'OK'}]}, 'ways': ['screen']},
          ],
          'outcome': {'front': 'org.videolan.vlc'}, 'at': 1765000000000, 'runs': 7, 'worked': 5,
          // A field a later build may add is ignored, never a reason to lose the skill.
          'somethingNewer': {'x': 1},
        },
      ];
      SharedPreferences.setMockInitialValues({'haley_taught_skills_v1': jsonEncode(old)});
      final store = HaleyTaughtSkills.instance;
      await store.load(again: true);
      final s = store.skills.single;
      expect(s.name, 'play {item} in VLC');
      expect(s.blanks, {'item': 'Blue Train'});
      expect(s.acts.map((a) => a.kind), ['play_media', 'setting', 'screen']);
      expect(s.acts.first.ways.toSet(), {SkillWay.direct, SkillWay.shell, SkillWay.screen});
      expect(s.acts.first.lastWay, SkillWay.screen);
      expect(s.acts[2].ways, [SkillWay.screen]);
      expect((s.runs, s.worked), (7, 5));
      expect(store.match('put on Kind of Blue')?.blanks, {'item': 'kind of blue'});

      await store.noteRun(s, true);
      final raw = (jsonDecode((await SharedPreferences.getInstance()).getString('haley_taught_skills_v1')!) as List).single as Map;
      expect(raw.keys, containsAll(['id', 'name', 'sayings', 'blanks', 'acts', 'outcome', 'at', 'runs', 'worked']));
      expect(raw['runs'], 8);
      expect(((raw['acts'] as List).first as Map).keys, containsAll(['kind', 'params', 'ways']));
      store.resetForTest();
    });
  });

  group('the goal loop', () {
    test('a saved planner skill is replayed step by step for the same goal, with no planning', () async {
      SharedPreferences.setMockInitialValues({});
      final store = SkillMemoryService.instance;
      await store.clear();
      final saved = await store.saveOrUpdate('go back and then home', const [
        TaskStep(action: TaskStep.actionPressBack),
        TaskStep(action: TaskStep.actionPressHome),
      ]);
      final calls = _fakeScreen();
      final executor = TaskExecutor.instance;
      final status = await executor.executeTask('Go back and then home.');
      expect(status, TaskStatus.success);
      expect(calls.where((c) => c != 'dumpScreen' && c != 'screenMark'), ['isServiceEnabled', 'pressKey back', 'pressKey home']);
      expect(executor.logs.map((l) => l.text), contains(contains('Skill replay completed')));
      final after = (await store.all()).single;
      expect(after.id, saved.id);
      expect(after.successCount, 1);
      await store.clear();
    });

    test('a replay whose screen step fails is kept as stale, not replayed again, and replaced when relearned', () async {
      SharedPreferences.setMockInitialValues({});
      final store = SkillMemoryService.instance;
      await store.clear();
      final saved = await store.saveOrUpdate('go back once', const [TaskStep(action: TaskStep.actionPressBack)]);
      final calls = _fakeScreen(ok: (m) => m != 'pressKey back');
      final executor = TaskExecutor.instance;
      await executor.executeTask('go back once');
      expect(calls, contains('pressKey back'));
      expect(executor.logs.map((l) => l.text), contains(contains('Skill replay failed')));
      final kept = (await store.all()).single;
      expect((kept.id, kept.stale), (saved.id, true));
      expect(await store.findMatch('go back once'), isNull);
      // Stale survives a restart of the store's file format.
      final raw = (jsonDecode((await SharedPreferences.getInstance()).getString('skill_memory_v1')!) as List).single as Map;
      expect(raw['stale'], true);
      // Learned again: the same entry, fresh.
      final again = await store.saveOrUpdate('go back once', const [TaskStep(action: TaskStep.actionPressHome)]);
      expect((again.id, again.stale), (saved.id, false));
      expect((await store.findMatch('go back once'))?.steps.single.action, TaskStep.actionPressHome);
      await store.clear();
    });

    test('with screen control off a saved planner skill is not replayed and is kept', () async {
      SharedPreferences.setMockInitialValues({});
      final store = SkillMemoryService.instance;
      await store.clear();
      await store.saveOrUpdate('go back once', const [TaskStep(action: TaskStep.actionPressBack)]);
      final calls = _fakeScreen(enabled: false);
      final executor = TaskExecutor.instance;
      expect(await executor.executeTask('go back once'), TaskStatus.failed);
      expect(calls, ['isServiceEnabled']);
      expect(executor.logs.map((l) => l.text), contains(contains('Screen control is unavailable')));
      expect((await store.all()).length, 1);
      await store.clear();
    });

    test('an offline (document) run never replays a screen skill, even with screen control on', () async {
      SharedPreferences.setMockInitialValues({});
      final store = SkillMemoryService.instance;
      await store.clear();
      await store.saveOrUpdate('go back once', const [TaskStep(action: TaskStep.actionPressBack)]);
      final calls = _fakeScreen();
      expect(await TaskExecutor.instance.executeTask('go back once', offline: true), TaskStatus.failed);
      expect(calls, isNot(contains('pressKey back')));
      expect((await store.all()).length, 1);
      await store.clear();
    });
  });

  group('a demonstration', () {
    test('keeps a note both engines read while it runs, and clears it when it ends', () async {
      SharedPreferences.setMockInitialValues({});
      _fakeScreen();
      final recorder = MacroRecorderService.instance;
      expect(await recorder.startRecording('Morning list'), isTrue);
      final prefs = await SharedPreferences.getInstance();
      final note = (jsonDecode(prefs.getString(MacroRecorderService.activeKey)!) as Map).cast<String, Object?>();
      expect(note.keys, containsAll(['goal', 'at', 'front', 'media', 'settings']));
      expect(note['goal'], 'Morning list');
      expect(note['front'], 'com.launcher');
      expect(MacroRecorderService.activeKey, 'haley_macro_active');

      recorder.nameIt('Evening list');
      expect(recorder.activeMacroGoal, 'Evening list');
      // Nothing was shown: nothing is learned, and the note is gone.
      expect(await recorder.stopRecording(), isNull);
      expect(prefs.getString(MacroRecorderService.activeKey), isNull);
      expect(recorder.isRecording, isFalse);
    });

    test('cancelling keeps nothing', () async {
      SharedPreferences.setMockInitialValues({});
      _fakeScreen();
      final recorder = MacroRecorderService.instance;
      expect(await recorder.startRecording('Throwaway'), isTrue);
      expect(await recorder.cancelRecording(), isTrue);
      expect((await SharedPreferences.getInstance()).getString(MacroRecorderService.activeKey), isNull);
      HaleyTaughtSkills.instance.resetForTest();
      await HaleyTaughtSkills.instance.load(again: true);
      expect(HaleyTaughtSkills.instance.skills, isEmpty);
    });
  });

  group('asking for a taught skill', () {
    test('words that are no skill, shortcut, app or close request are left for the other routes', () async {
      SharedPreferences.setMockInitialValues({});
      HaleyTaughtSkills.instance.resetForTest();
      expect(await HaleySkillPhone.answer('what is the capital of France'), isNull);
      expect(await HaleySkillPhone.unknown('what is the capital of France'), isNull);
    });

    test('a named skill that is not saved is said so and nothing runs', () async {
      SharedPreferences.setMockInitialValues({});
      HaleyTaughtSkills.instance.resetForTest();
      final calls = _fakeScreen();
      expect(await HaleySkillPhone.answer('run macro nowhere'), contains('do not have a skill'));
      expect(calls, isEmpty);
    });
  });
}
