import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/services/haley_learning_index.dart';
import 'package:private_agent/services/haley_pipeline_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The workflow row of the learning index must cover the modern
// Studio store, and forgetting an imported name must remove it from both stores.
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

  test('Studio workflows are listed, and the same name in both stores is two, each forgotten by itself', () async {
    SharedPreferences.setMockInitialValues({
      'haley.studio.graphs.v1': jsonEncode({'Studio Flow': 'wire', 'Morning Flow': 'wire'}),
      'haley.studio.legacyImported': true,
      'haley.pipelines.v2': jsonEncode({'Morning Flow': graph('Morning Flow', 'trim'), 'Old Flow': graph('Old Flow', 'trim')}),
    });
    final index = HaleyLearningIndex();
    final groups = await index.list();
    final workflows = groups.firstWhere((g) => g.store.id == 'workflows').entries;
    expect(workflows.map((e) => e.label), containsAll(['Studio Flow', 'Morning Flow', 'Old Flow']));
    expect(workflows.where((e) => e.label == 'Morning Flow'), hasLength(2), reason: 'two workflows may carry one name');

    expect(await index.forgetThat('Morning Flow'), allOf(contains('Studio workflow'), contains('text workflow'), isNot(contains('Forgotten'))));
    final studio = workflows.firstWhere((e) => e.id == 'studio:Morning Flow');
    expect(await groups.firstWhere((g) => g.store.id == 'workflows').store.forget(studio.id), isTrue);
    expect(StudioSession.instance.hasSaved('Morning Flow'), isFalse);
    await HaleyPipelineStore.instance.load();
    expect(HaleyPipelineStore.instance.names, contains('Morning Flow'),
        reason: 'the other one of that name was not asked about');

    expect(await index.forgetThat('Studio Flow'), contains('Forgotten'));
    expect(StudioSession.instance.savedNames, isEmpty);
  });
}
