import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_work.dart';
import 'package:private_agent/widgets/haley_run_card.dart';

// Owner, Dec 8: "anything that has a progress bar or progress indicator should be included in the
// Cue card menu."
void main() {
  testWidgets('a download and a backup are listed in the queue card with their bars', (tester) async {
    addTearDown(() => HaleyWork.others.value = const []);
    await tester.pumpWidget(MaterialApp(
      // The test checks queue rows, not the Android InkSparkle shader.
      theme: ThemeData(splashFactory: InkRipple.splashFactory),
      home: const Scaffold(body: HaleyRunCard(accent: Colors.cyan)),
    ));
    expect(find.byKey(const ValueKey('haley-run-card')), findsNothing);
    HaleyWork.others.value = [
      {'key': 'download-gemma', 'title': 'Gemma', 'text': 'Downloading', 'done': 1200, 'total': 2400, 'stop': true},
      {'key': 'work-1', 'title': 'Making your backup', 'text': '', 'done': 0, 'total': 0},
    ];
    await tester.pump();
    expect(find.text('View queue · 2 working'), findsOneWidget);
    await tester.tap(find.text('View queue · 2 working'));
    await tester.pump();
    expect(find.text('Downloading · 50%'), findsOneWidget);
    expect(find.text('Making your backup'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
    expect(find.text('Stop'), findsOneWidget, reason: 'only what can be stopped');
    expect(find.text('Cancel everything left'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
