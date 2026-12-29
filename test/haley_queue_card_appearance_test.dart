import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/services/haley_run.dart';
import '../lib/widgets/haley_run_card.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('queue stays readable at large text size in $brightness', (
      tester,
    ) async {
      final scheme = ColorScheme.fromSeed(
        seedColor: Colors.cyan,
        brightness: brightness,
      );
      final run = HaleyRun(
        42,
        'Open my pictures and generate another one',
        ['Open the last three pictures from my phone', 'Make a small blue cube'],
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                disableAnimations: true,
              ),
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: SingleChildScrollView(
                      child: HaleyRunCard(run: run, accent: Colors.cyan),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final first = find.text('Open the last three pictures from my phone');
      expect(tester.widget<Text>(first).style?.color, scheme.onSurface);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final cancel = find.byKey(const ValueKey('haley-run-skip-1'));
      expect(tester.getSize(cancel).height, greaterThanOrEqualTo(48));
    });
  }

  testWidgets('only jobs with progress show bars, including a measured zero', (tester) async {
    final r = HaleyRun(43, 'Three independent jobs', ['No bar', 'Unknown total', 'Measured']);
    for (final step in r.steps) {
      step.state = RunState.running;
    }
    r.steps[1].hasProgress = true;
    r.steps[2]
      ..hasProgress = true
      ..total = 12;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HaleyRunCard(run: r, accent: Colors.cyan)),
    ));

    final absent = find.byKey(const ValueKey('haley-run-progress-1'));
    final unknown = find.byKey(const ValueKey('haley-run-progress-2'));
    final measured = find.byKey(const ValueKey('haley-run-progress-3'));
    expect(absent, findsNothing);
    expect(tester.widget<LinearProgressIndicator>(unknown).value, isNull);
    expect(tester.widget<LinearProgressIndicator>(measured).value, 0);
    final restored = RunStep.fromJson(r.steps[1].toJson(), live: true);
    expect(restored.hasProgress, isTrue);
    expect(restored.total, 0);
    expect(RunStep.fromJson(r.steps[1].toJson()).hasProgress, isFalse);
  });
}
