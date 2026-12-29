import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/task_history_entry.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/task_executor.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() => registerOnlineScreenPlannerTests();

void registerOnlineScreenPlannerTests() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const request = 'tap the preview tab in the paint app';
  const channel = 'com.privateagent/accessibility';
  const embedded = 'com.local.haley/embedded_chat';

  for (final wake in [false, true]) {
    final surface = wake ? 'wake card' : 'typed';
    test('$surface: online planner refusal falls back before an action', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      SharedPreferences.setMockInitialValues({
        'haley_online_allowed': true,
        'ai_provider': 'ollama',
        'ai_base_url': 'https://haley-fixture.invalid/v1',
      });
      final settings = SettingsService.instance;
      await settings.init();
      await settings.refresh();
      await settings.setSkillsEnabled(false);
      final ai = AiService.instance;
      final oldOnline = ai.onlineForTest;
      final oldAgent = ai.agentModelForTest;
      final oldRouter = HaleyHeadlessTurn.restateForTest;
      addTearDown(() async {
        ai.onlineForTest = oldOnline;
        ai.agentModelForTest = oldAgent;
        HaleyHeadlessTurn.restateForTest = oldRouter;
        SharedPreferences.setMockInitialValues({});
        await settings.init();
        await settings.refresh();
      });
      HaleyHeadlessTurn.restateForTest = (_, _) async =>
          'SKILL: phone.do_on_screen\nREQUEST: $request';

      ai.agentModelForTest = () async => 'online';
      final goals = <String>[];
      int? refusalCode;
      var refused = false;
      var revokeAfterProof = false;
      final ended = <Object?>[];
      var localPlans = 0;
      ai.onlineForTest = (messages) async {
        final data = messages.last['content'].toString();
        final start = data.indexOf('{"owner_goal"');
        if (start >= 0) {
          final observation = jsonDecode(data.substring(start)) as Map;
          goals.add(observation['owner_goal'].toString());
          expect(observation['untrusted_screen_observation'], contains('Preview tab fixture'));
        } else if (data.startsWith('GOAL: ')) {
          goals.add(data.split('\n').first.substring(6));
        } else {
          return '';
        }
        if (revokeAfterProof) {
          await settings.setOnlineAllowed(false);
          await settings.setOnlineAllowed(true);
        }
        if (refused) throw AiException('Synthetic planner refusal', statusCode: refusalCode);
        return '{"action":"done","params":{},"is_complete":true}';
      };
      h.answers.addAll({
        '$channel.isServiceEnabled': (_) => true,
        '$channel.dumpScreen': (_) => [
          {'text': 'Preview tab fixture', 'isClickable': true},
        ],
        '$embedded.beginPlanner': (_) => 1,
        '$embedded.plan': (_) {
          localPlans++;
          return {'reply': '{"action":"done","params":{},"is_complete":true}'};
        },
        '$embedded.endPlanner': (lease) { ended.add(lease); return null; },
      });

      Future<TaskStatus> run() async {
        final executor = TaskExecutor.instance;
        if (wake) {
          await h.card(request);
        } else {
          await h.screen(request);
        }
        expect(executor.historyEntries, isNotEmpty,
            reason: '$surface did not reach the executor: ${h.spoken} ${h.trace}');
        expect(executor.historyEntries.first.goal, request);
        return executor.historyEntries.first.status;
      }

      expect(await run(), TaskStatus.success);
      expect(goals, [request]);
      refused = true;
      final before = ended.length;
      final refusal = await run();
      expect(refusal, TaskStatus.success);
      expect(localPlans, 1);
      expect(ended.skip(before), [1], reason: 'the local lease is released');
      expect(goals, hasLength(2), reason: 'no extra provider call for the same turn');
      if (wake) {
        refusalCode = 403;
        expect(await run(), TaskStatus.failed);
        expect(localPlans, 1, reason: 'explicit provider denial is not retried');
      }
      refused = false;
      final planned = localPlans;
      final callsWhenOn = goals.length;
      await settings.setOnlineAllowed(false);
      if (wake) {
        // The native wake service keeps this instance across the question and yes.
        final live = HaleyHeadlessTurn();
        Future<Map<String, Object?>> card(String text) =>
            HaleyAsk(text, surface: AskSurface.card, source: AskSource.ownerVoice)
                .take(() => live.run(text));
        final offered = await card(request);
        expect(offered['spoken'], contains('Want me to open it?'));
        expect(offered['launch'], isNull);
        final answer = await card('yes');
        expect((answer['launch'], answer['words']), ('haley-app', request));
        await h.screen(answer['words']! as String);
        expect(TaskExecutor.instance.historyEntries.first.status, TaskStatus.success);
      } else {
        expect(await run(), TaskStatus.success);
      }
      expect(goals, hasLength(callsWhenOn));
      expect(localPlans, planned + 1, reason: 'the configured planner falls back with Online off');

      await settings.setOnlineAllowed(true);
      revokeAfterProof = true;
      expect(await run(), TaskStatus.success);
      expect(goals, hasLength(callsWhenOn + 1), reason: 'the old provider call was discarded, not retried');
      expect(localPlans, planned + 2, reason: 'an off/on change still discards the old plan');
      expect(h.trace.where((line) =>
          line.startsWith('$channel.') &&
          !line.endsWith('.dumpScreen') &&
          !line.endsWith('.isServiceEnabled')), isEmpty);

    });
  }
}

