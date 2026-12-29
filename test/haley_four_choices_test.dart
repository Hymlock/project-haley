import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/jarvis_settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/personality_service.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('the four choices use the real dispatcher on screen and wake card', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final persona = PersonalityService.instance;
    final follow = <String, Object?>{'mode': 'OFF', 'seconds': 8};
    h.answers['com.local.haley/local_voice.followUp'] = (_) => follow;
    h.answers['com.local.haley/local_voice.setFollowUp'] = (args) {
      follow.addAll((args! as Map).cast<String, Object?>());
      return follow;
    };
    await h.screen('set your personality style to Friend');
    expect(persona.archetype, PersonalityArchetype.companion);
    expect(h.spoken, contains('companion'));
    await h.card('set your personality style to Exec');
    expect(persona.archetype, PersonalityArchetype.executive);
    expect(h.spoken, contains('executive'));
    await h.screen('set your formality to casual');
    expect(persona.formality, FormalityLevel.casual);
    await h.card('set your formality to formal');
    expect(persona.formality, FormalityLevel.formal);
    await h.screen('set your humor to subtle');
    expect(persona.humor, HumorLevel.subtle);
    await h.card('set your humor to high');
    expect(persona.humor, HumorLevel.high);
    await h.screen('set the listening time to 6 seconds');
    expect((follow['mode'], follow['seconds']), ('FIXED', 6));
    await h.card('set the listening time to at least 12 seconds');
    expect((follow['mode'], follow['seconds']), ('AT_LEAST', 12));
    await h.card('set your formality to purple');
    expect(h.spoken, contains('I left it unchanged.'));
    expect(persona.formality, FormalityLevel.formal);
    expect(h.asked, isEmpty);
  });

  testWidgets('the three visible personality controls write the same choices', (t) async {
    SharedPreferences.setMockInitialValues({
      'personality_archetype': 'jarvis',
      'personality_formality': 'balanced',
      'personality_humor': 'none',
    });
    await t.runAsync(PersonalityService.instance.reload);
    await t.pumpWidget(const MaterialApp(home: JarvisSettingsScreen(open: 'personality')));
    await t.pumpAndSettle();
    for (final name in ['Friend', 'Casual', 'High']) {
      final button = find.text(name);
      await t.ensureVisible(button);
      await t.tap(button);
      await t.pumpAndSettle();
    }
    final p = await SharedPreferences.getInstance();
    expect(p.getString('personality_archetype'), 'companion');
    expect(p.getString('personality_formality'), 'casual');
    expect(p.getString('personality_humor'), 'high');
  });
}
