import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/models/skill.dart';
import 'package:private_agent/services/haley_approvals.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_learning_index.dart';
import 'package:private_agent/services/haley_learned_meaning.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_pipeline_store.dart';
import 'package:private_agent/services/haley_route_choice.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:private_agent/services/skill_memory_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// W4.1 acceptance: list and forget on the production classes, in every store the index
// points at. Each store is seeded through its own production API (or its exact stored
// shape), listed through the index, and forgotten through the index; the owning store
// itself is then checked empty, proving the forget went through it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String graph(String name, String op) => jsonEncode({
        'version': 2,
        'name': name,
        'output': 'n1',
        'nodes': [
          {'id': 'n1', 'operation': op, 'inputs': ['input'], 'contains': ''},
        ],
      });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'haley.pipelines.v2': jsonEncode({'Morning Flow': graph('Morning Flow', 'trim')}),
      'haley_learned_settings_v1': jsonEncode([
        {
          'label': 'Reading mode',
          'table': 'system',
          'name': 'reading_mode',
          'a': '0',
          'b': '1',
          'build': 'test-build',
          'proven': true,
          'screen': 'Display',
          'at': 1,
        },
      ]),
      'skill_memory_v1': jsonEncode([
        Skill(id: 'macro-1', goal: 'water the plants', steps: const []).toJson(),
      ]),
    });
    SkillMemoryService.instance.forgetCacheForTest();
    await HaleyNameMatch.instance.remember('call', 'mum', 'Mum Mobile');
    final xp = HaleyExperience.instance;
    final turn = 'index-turn-${DateTime.now().microsecondsSinceEpoch}';
    xp.consent(turn, HaleyLearnedMeaning.skillId, 'my_photos', 'phone_gallery');
    await xp.observe(turn, HaleyLearnedMeaning.skillId, 'my_photos', 'phone_gallery', HaleyChoiceOutcome.done);
    await HaleyTaughtSkills.instance.keep(TaughtSkill(id: 'ts-1', name: 'gym routine', acts: const []));
    await HaleyApprovals.instance.init();
    await HaleyApprovals.instance.setAlways('memory.save', true);
  });

  test('the production index lists every store', () async {
    final index = HaleyLearningIndex();
    final groups = {for (final g in await index.list()) g.store.id: g.entries};
    expect(groups['names']!.single.label, contains('Mum Mobile'));
    expect(groups['meanings']!.single.label, contains('my photos'));
    expect(groups['settingRoutes']!.single.label, 'Reading mode');
    expect(groups['taughtSkills']!.single.label, 'gym routine');
    expect(groups['workflows']!.single.label, 'Morning Flow');
    expect(groups['macros']!.single.label, 'water the plants');
    expect(groups['alwaysAllow']!.single.id, 'memory.save');
    final said = await index.whatWasLearned();
    for (final word in ['Mum Mobile', 'Reading mode', 'gym routine', 'Morning Flow', 'water the plants']) {
      expect(said, contains(word), reason: word);
    }
  });

  test('forgetting through the index empties each owning store', () async {
    final index = HaleyLearningIndex();

    expect(await index.forgetThat('Mum Mobile'), contains('Forgotten'));
    expect(await HaleyNameMatch.instance.taught('call', 'mum'), isNull);

    expect(await index.forgetThat('my photos'), contains('Forgotten'));
    expect(await HaleyExperience.instance.lessons(), isEmpty);

    expect(await index.forgetThat('Reading mode'), contains('Forgotten'));
    expect((await index.list()).firstWhere((g) => g.store.id == 'settingRoutes').entries, isEmpty);

    expect(await index.forgetThat('gym routine'), contains('Forgotten'));
    expect(HaleyTaughtSkills.instance.skills.where((s) => s.id == 'ts-1'), isEmpty);

    expect(await index.forgetThat('Morning Flow'), contains('Forgotten'));
    await HaleyPipelineStore.instance.load();
    expect(HaleyPipelineStore.instance.names, isEmpty);

    expect(await index.forgetThat('water the plants'), contains('Forgotten'));
    expect(await SkillMemoryService.instance.all(), isEmpty);

    expect(await index.forgetThat('saving, changing or forgetting memories'), contains('Forgotten'));
    expect(HaleyApprovals.instance.isAlways('memory.save'), isFalse);
  });
}
