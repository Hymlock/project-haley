import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_triggers.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('leaving a named place invalidates its locked arrival, not other places', () async {
    await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final session = StudioSession(prefs: () async => prefs);
    await session.load();
    var unlocked = false;
    var now = DateTime(2026, 12, 16);
    final ran = <String>[];
    final triggers = StudioTriggers(session: session, prefs: () async => prefs,
        events: const Stream.empty(), clock: () => now, ask: (_) async => true,
        unlocked: () async => unlocked,
        places: () async => [{'name': 'Home'}, {'name': 'Studio'}],
        start: (workflow, _) async => ran.add(workflow));
    final voice = StudioVoice(session, triggers);
    addTearDown(() {
      HaleyQuestions.instance.clear();
      triggers.dispose();
      session.dispose();
    });
    const kind = StudioTriggerKind.place;
    for (final place in ['Home', 'Studio']) {
      await voice.answerTriggeredRequest('when I get $place turn on wifi', active: () => true);
      expect(await voice.answerTriggeredRequest('yes', active: () => true), startsWith('Saved'));
    }
    await triggers.setOn(kind, true);
    await triggers.context(kind, 'arrive', 'Home');
    await triggers.context(kind, 'arrive', 'Studio');
    await Future<void>.delayed(Duration.zero);
    expect(triggers.recent.where((s) => s.contains('waits until')), hasLength(2));
    await triggers.context(kind, 'leave', 'Home');
    unlocked = true;
    await triggers.release();
    await Future<void>.delayed(Duration.zero);
    expect(ran, ['turn on Wi-Fi at Studio']);
    now = now.add(const Duration(minutes: 10));
    expect(await triggers.context(kind, 'arrive', 'Home'), ['turn on Wi-Fi at Home']);
    await Future<void>.delayed(Duration.zero);
    expect(ran, ['turn on Wi-Fi at Studio', 'turn on Wi-Fi at Home']);
  });
}
