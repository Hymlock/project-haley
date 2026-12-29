import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_pipeline_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  String g(String name, String op) => jsonEncode({
        'version': 2, 'name': name, 'output': 'n1',
        'nodes': [{'id': 'n1', 'operation': op, 'inputs': ['input'], 'contains': ''}],
      });

  test('saved graphs are validated on save and on load; broken entries are dropped', () async {
    SharedPreferences.setMockInitialValues({'haley.pipelines.v2': jsonEncode({'Bad': '{"version":1}', 'Shout': g('Shout', 'uppercase')})});
    final s = HaleyPipelineStore.instance;
    await s.load();
    expect(s.names, ['Shout']);
    await expectLater(s.save(g('Evil', 'shell')), throwsA(isA<PipelineError>()));
    await s.save(g('Trim', 'trim'));
    await s.load();
    expect(s.names, ['Shout', 'Trim']);
    await s.remove('Trim');
    expect(s.names, ['Shout']);
  });
}
