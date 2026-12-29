import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_timers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('typed and Home dispatcher finish the same timer and torch steps in order', () async {
    const request = 'set a timer for 10 minutes and turn on the flashlight';
    const notifications = 'dexterous.com/flutter/local_notifications';
    final h = await HaleyBothWays.start(binding, standIn: false);
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    final effects = <String>[];
    h.answers.addAll({
      'haley/clock_commands.clockChoice': (_) => <Object?>[],
      'haley/clock_commands.timerNote': (_) => 'off',
      '$notifications.initialize': (_) => true,
      '$notifications.canScheduleExactNotifications': (_) => true,
      '$notifications.zonedSchedule': (_) {
        effects.add('timer');
        return null;
      },
      '$notifications.show': (_) => null,
      'com.privateagent/accessibility.setTorch': (args) {
        expect(args, {'enable': true});
        effects.add('torch');
        return true;
      },
    });

    Future<void> check() async {
      final run = HaleyRuns.instance.runs.firstWhere((r) => r.steps.length == 2);
      expect(run.steps.map((s) => s.text),
          ['set a timer for 10 minutes', 'turn on the flashlight']);
      expect(run.steps.map((s) => s.state), [RunState.done, RunState.done]);
      expect(effects, ['timer', 'torch'], reason: 'each happened exactly once and in order');
      final timers = await HaleyTimers.instance.active();
      expect(timers.single.secs, 600);
    }
    await h.screen(request);
    await check();

    await (await SharedPreferences.getInstance()).remove('haley_timers_v1');
    effects.clear();
    HaleyRuns.instance.resetForTest();
    HaleyHeadlessTurn.cardUnlocked = true;
    final done = Completer<void>();
    final turn = HaleyHeadlessTurn(
      now: () => '9:00 AM',
      jobs: () async => h.queue,
      deviceFacts: (_, [a]) async => null,
      images: (_, [a]) async => null,
      audio: (_, [a]) async => null,
      announce: (event) {
        if (event['kind'] == 'run' && event['over'] == true && !done.isCompleted) done.complete();
      },
    );
    final out = await HaleyAsk(request,
        surface: AskSurface.card, source: AskSource.ownerVoice).take(
        () => turn.dispatchFromHome(request));
    expect(out['handled'], isTrue);
    if (out['working'] == true) await done.future.timeout(const Duration(seconds: 5));
    await check();
  });
}
