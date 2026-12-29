import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_pipeline_store.dart';
import 'package:private_agent/widgets/glass_widgets.dart';
import 'package:private_agent/widgets/haley_tools_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('manual translate and saved workflow call the shared services', (tester) async {
    SharedPreferences.setMockInitialValues({
      'haley.pipelines.v2': jsonEncode({
        'Morning': jsonEncode({
          'version': 2, 'name': 'Morning', 'output': 'n1',
          'nodes': [{'id': 'n1', 'operation': 'uppercase', 'inputs': ['input'], 'contains': ''}],
        }),
      }),
    });
    await HaleyPipelineStore.instance.load();
    final calls = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: HaleyToolsCard(
            translate: (t, f, to) async {
              calls.add('tr:$t:$f:$to');
              return 'Buenos días';
            },
            runWorkflow: (n, i) async {
              calls.add('wf:$n:$i');
              return 'done';
            },
          ),
        ),
      ),
    ));
    await tester.enterText(find.widgetWithText(TextField, 'Text'), 'Good morning');
    await tester.tap(find.widgetWithText(GlassPill, 'Translate'));
    await tester.pumpAndSettle();
    expect(calls, ['tr:Good morning:en:es']);
    expect(find.text('Buenos días'), findsOneWidget);
    await tester.tap(find.byTooltip('Swap languages'));
    await tester.pump();
    await tester.tap(find.widgetWithText(GlassPill, 'Translate'));
    await tester.pumpAndSettle();
    expect(calls.last, 'tr:Good morning:es:en');
    expect(HaleyPipelineStore.instance.names, ['Morning']);
    {
      await tester.ensureVisible(find.text('Morning'));
      await tester.tap(find.text('Morning'));
      await tester.pumpAndSettle();
      expect(calls.last, 'wf:Morning:');
    }
  });
}
