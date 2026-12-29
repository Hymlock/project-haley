import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/skill.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/models/task_step.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/services/skill_memory_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A goal the planner once reached by tapping through Settings, and that came down to one
// switch with a direct route, is asked for by that route the next time. The goal loop, the
// skill store, the bridge and Haley's shell client are the real ones; the phone's two channels
// (her shell, screen control) are the pretend part.

const _adb = MethodChannel('haley/adb');
const _screen = MethodChannel('com.privateagent/accessibility');
const _build = 'nubia/NX769J/1:15/AQ3A/one:user/release-keys';
const _reading = 'learned:system/reading_mode';

class Phone {
  String value = '0';
  bool connected = true;
  final sent = <String>[], taps = <String>[];

  /// What a write does: 'ok', 'silent' (no answer, no effect), 'ignored' (answered, no effect)
  /// or 'refused' (the phone says no in words).
  String writes = 'ok';

  void install() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_adb, (call) async {
      if (call.method == 'connect') return connected;
      if (call.method != 'run') return null;
      final c = '${(call.arguments as Map)['command']}';
      sent.add(c);
      if (c == 'getprop ro.build.fingerprint') return _build;
      if (c.startsWith('settings get')) return value;
      if (c.startsWith('settings put')) {
        if (writes == 'silent') return null;
        if (writes == 'refused') return 'Error: denied';
        if (writes == 'ok') value = c.split(' ').last;
        return '';
      }
      return '';
    });
    m.setMockMethodCallHandler(_screen, (call) async {
      if (call.method == 'pressKey' || call.method == 'clickText') taps.add(call.method);
      return switch (call.method) {
        'isServiceEnabled' => true,
        'dumpScreen' => const <Object?>[],
        _ => true,
      };
    });
    addTearDown(() {
      m.setMockMethodCallHandler(_adb, null);
      m.setMockMethodCallHandler(_screen, null);
    });
  }

  List<String> get puts => [for (final c in sent) if (c.startsWith('settings put')) c];
}

Future<Skill> saved({Map<String, Object?>? direct = const {'setting': _reading, 'value': '1'}}) async {
  final store = SkillMemoryService.instance;
  await store.clear();
  return store.saveOrUpdate('turn on reading mode', const [TaskStep(action: TaskStep.actionPressBack), TaskStep(action: TaskStep.actionPressHome)],
      direct: direct);
}

void main() {
  setUp(() => HaleySettingBridge.builtForTest = true);
  tearDown(() => HaleySettingBridge.builtForTest = null);
  TestWidgetsFlutterBinding.ensureInitialized();
  late Phone phone;

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'haley_learn_settings': true,
      'haley_direct_setting_routes': true,
      'haley_learned_settings_v1': jsonEncode([
        {'label': 'reading mode', 'table': 'system', 'name': 'reading_mode', 'a': '0', 'b': '1', 'build': _build, 'proven': true, 'at': 1}
      ]),
    });
    phone = Phone()..install();
  });
  tearDown(() => SkillMemoryService.instance.clear());

  group('replaying', () {
    test('the route sets it: one command, not one tap, and the skill is counted as used', () async {
      await saved();
      expect(await TaskExecutor.instance.executeTask('Turn on reading mode.'), TaskStatus.success);
      expect(phone.puts, ['settings put system reading_mode 1']);
      expect(phone.taps, isEmpty);
      expect((await SkillMemoryService.instance.all()).single.successCount, 1);
    });

    test('already set that way: nothing is written or tapped', () async {
      await saved();
      phone.value = '1';
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.puts, isEmpty);
      expect(phone.taps, isEmpty);
    });

    test('the shell away: the memorized steps are the backup, and the route is first again once it is back', () async {
      await saved();
      phone.connected = false;
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.puts, isEmpty);
      expect(phone.taps, ['pressKey', 'pressKey']);
      phone
        ..connected = true
        ..taps.clear();
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.puts, hasLength(1));
      expect(phone.taps, isEmpty);
    });

    test('the phone says no in words: nothing happened, so the steps run', () async {
      await saved();
      phone.writes = 'refused';
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.taps, ['pressKey', 'pressKey']);
    });

    test('the phone answered and the value is still the old one: the way is dropped, the steps run, and she says so', () async {
      await saved();
      phone.writes = 'ignored';
      final executor = TaskExecutor.instance;
      expect(await executor.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.taps, ['pressKey', 'pressKey']);
      expect(executor.logs.map((l) => l.text), contains('The fast way for reading mode stopped working, so I used the screen.'));
      phone.sent.clear();
      expect(await executor.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.puts, isEmpty);
    });

    test('a way learned since: the plain request is one command, with no memorized skill at all', () async {
      await SkillMemoryService.instance.clear();
      final prefs = await SharedPreferences.getInstance();
      final rows = jsonDecode(prefs.getString('haley_learned_settings_v1')!) as List;
      (rows.single as Map)['on'] = '1';
      await prefs.setString('haley_learned_settings_v1', jsonEncode(rows));
      expect(await TaskExecutor.instance.executeTask('switch reading mode on please'), TaskStatus.success);
      expect(phone.puts, ['settings put system reading_mode 1']);
      expect(phone.taps, isEmpty);
    });

    test('sent and never answered: no taps, no new plan, said plainly, and the skill is kept', () async {
      await saved();
      phone.writes = 'silent';
      final executor = TaskExecutor.instance;
      expect(await executor.executeTask('turn on reading mode'), TaskStatus.failed);
      expect(phone.taps, isEmpty);
      expect(phone.puts, hasLength(1));
      expect(executor.logs.map((l) => l.text), contains(contains('never heard back')));
      expect(executor.logs.map((l) => l.text), isNot(contains(contains('falling back to AI planning'))));
      expect((await SkillMemoryService.instance.all()).single.stale, isFalse);
    });

    test('a skill with no direct outcome replays exactly as before', () async {
      await saved(direct: null);
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.puts, isEmpty);
      expect(phone.taps, ['pressKey', 'pressKey']);
    });

    test('the learning switch turned off: the route is not used, the steps are', () async {
      await saved();
      (await SharedPreferences.getInstance()).setBool('haley_learn_settings', false);
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.puts, isEmpty);
      expect(phone.taps, ['pressKey', 'pressKey']);
    });

    test('the gate closed: stored proofs and learned rows activate nothing, the steps run as before', () async {
      await saved();
      (await SharedPreferences.getInstance()).setBool('haley_direct_setting_routes', false);
      expect(await TaskExecutor.instance.executeTask('turn on reading mode'), TaskStatus.success);
      expect(phone.sent, isEmpty, reason: 'not one command of this feature goes out');
      expect(phone.taps, ['pressKey', 'pressKey']);
    });

    test('the direct outcome survives the store\'s file format; a damaged one is dropped', () async {
      await saved();
      final raw = (jsonDecode((await SharedPreferences.getInstance()).getString('skill_memory_v1')!) as List).single as Map<String, dynamic>;
      expect(raw['direct'], {'setting': _reading, 'value': '1'});
      expect(Skill.fromJson(raw).direct, {'setting': _reading, 'value': '1'});
      expect(Skill.fromJson({...raw, 'direct': 'x'}).direct, isNull);
      expect(Skill.fromJson({...raw, 'direct': {'setting': 7}}).direct, isNull);
    });
  });

  group('what counts as "this run was that one switch"', () {
    const nav = [
      TaskStep(action: TaskStep.actionOpenApp, params: {'app': 'Settings'}),
      TaskStep(action: TaskStep.actionClickText, params: {'text': 'Display'}),
      TaskStep(action: TaskStep.actionClickText, params: {'text': 'Reading mode'}),
    ];
    const before = <String, Object>{_reading: '0', 'route:dark_theme': false};
    const names = {_reading: 'reading mode', 'route:dark_theme': 'dark theme'};

    test('the switch that changed has to be the one that was asked for or tapped, by name', () {
      const display = [
        TaskStep(action: TaskStep.actionOpenApp, params: {'app': 'Settings'}),
        TaskStep(action: TaskStep.actionClickText, params: {'text': 'Display'}),
        TaskStep(action: TaskStep.actionClickText, params: {'text': 'Extra dim'}),
      ];
      // Reading mode changed by itself while something else in Settings was tapped.
      expect(TaskExecutor.directOutcomeOf(display, before, {...before, _reading: '1'}, labels: names, said: 'turn on extra dim'), isNull);
      // Named in the request, though the taps went by other words.
      expect(TaskExecutor.directOutcomeOf(display, before, {...before, _reading: '1'}, labels: names, said: 'turn on reading mode'), isNotNull);
      // Another common name for the same switch counts.
      expect(
          TaskExecutor.directOutcomeOf(display, before, {...before, 'route:dark_theme': true}, labels: names, said: 'switch to dark mode'),
          {'setting': 'route:dark_theme', 'value': true});
      // A route nobody has a name for is never the outcome.
      expect(TaskExecutor.directOutcomeOf(nav, before, {...before, _reading: '1'}), isNull);
    });

    test('only moving around Settings, one routed switch changed', () {
      expect(TaskExecutor.directOutcomeOf(nav, before, {...before, _reading: '1'}, labels: names), {'setting': _reading, 'value': '1'});
    });

    test('nothing changed, or two changed: not kept as a switch', () {
      expect(TaskExecutor.directOutcomeOf(nav, before, before, labels: names), isNull);
      expect(TaskExecutor.directOutcomeOf(nav, before, {_reading: '1', 'route:dark_theme': true}, labels: names), isNull);
    });

    test('another app opened, something typed, or a tool used: the steps are the skill', () {
      for (final extra in const [
        TaskStep(action: TaskStep.actionOpenApp, params: {'app': 'Spotify'}),
        TaskStep(action: TaskStep.actionTypeText, params: {'text': 'hello'}),
        TaskStep(action: 'doc_write'),
      ]) {
        expect(TaskExecutor.directOutcomeOf([...nav, extra], before, {...before, _reading: '1'}, labels: names), isNull, reason: extra.action);
      }
    });

    test('Home pressed on the way, Settings not opened first, or a route unread afterwards: the steps are the skill', () {
      const after = <String, Object>{_reading: '1', 'route:dark_theme': false};
      expect(TaskExecutor.directOutcomeOf([...nav, const TaskStep(action: TaskStep.actionPressHome)], before, after, labels: names), isNull);
      expect(TaskExecutor.directOutcomeOf(nav.sublist(1), before, after, labels: names), isNull);
      expect(TaskExecutor.directOutcomeOf(nav, before, const {_reading: '1'}, labels: names), isNull, reason: 'dark theme was not read again: it may have changed too');
    });

    test('no routes on this phone: nothing is ever compiled', () {
      expect(TaskExecutor.directOutcomeOf(nav, const {}, const {_reading: '1'}, labels: names), isNull);
    });
  });
}
