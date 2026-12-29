import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_card_modes.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_router.dart';
import 'package:private_agent/services/routine_automation_service.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const request = 'give me my morning briefing';

  test('only an explicitly started morning routine authorizes room changes', () {
    for (final t in ['run my morning routine', 'please start my morning', 'Begin the morning routine.']) {
      expect(RoutineAutomationService.startsMorningRoutine(t), isTrue, reason: t);
    }
    for (final t in [request, 'good morning', 'what is my morning routine', 'tell me how to run my morning routine']) {
      expect(RoutineAutomationService.startsMorningRoutine(t), isFalse, reason: t);
    }
  });

  test('app and wake briefing read information without sending any room or weather requests', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final actions = <String>[];
    final old = HaleyCardModes.shellForTest;
    addTearDown(() => HaleyCardModes.shellForTest = old);
    HaleyCardModes.shellForTest = (words) async {
      actions.add(words);
      if (words.contains('--get')) {
        return words.contains('--set') ? 'volume is 9 in range [0..15]' : 'volume is 5 in range [0..15]';
      }
      if (words.contains('HALEY_READY')) return 'HALEY_READY';
      return '191 0';
    };
    h.answers['com.privateagent/accessibility.getBatteryStatus'] = (_) => {'level': 76};
    h.answers['haley/calendar.granted'] = (_) => true;
    h.answers['haley/calendar.events'] = (args) {
      final from = (args as Map)['from'] as int;
      return [{'id': 5, 'begin': from + 3600000, 'end': from + 7200000, 'title': 'Sample calendar entry'}];
    };
    for (final run in [h.screen, h.card]) {
      await run(request);
      expect(h.spoken, contains('76% battery'));
      expect(h.spoken, contains('Sample calendar entry'));
      expect(h.trace, contains('haley/calendar.events'));
      expect(h.trace, isNot(contains('com.local.haley/location.fix')));
      expect(h.trace.where((m) => m.startsWith('haley/media.') || m.contains('Brightness')), isEmpty);
      expect(actions, isEmpty);
    }
    expect(h.result['privateRead'], true);

    await h.card(request, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(h.trace, isNot(contains('haley/calendar.events')));
    expect(actions, isEmpty);

    await h.screen('run my morning routine');
    expect(actions.where((s) => s.contains('--set')), hasLength(1));
    expect(actions.where((s) => s.contains('screen_brightness 191')), hasLength(1));
    expect(h.spoken, contains('I set the media volume to 60 percent and the brightness to 75 percent.'));
  });

  test('the shared direct route does not read an unlocked briefing inside a queue or behind a lock', () async {
    final intent = JarvisIntent.fallback(request);
    expect(await HaleyRouter.answer(intent, request, allowPrivateListRead: false), contains('outside the queue'));
    expect(await runZoned(() => HaleyRouter.answer(intent, request),
        zoneValues: {HaleyExperience.lockedZoneKey: true}), RoutineAutomationService.unlockMorning);
  });
}
