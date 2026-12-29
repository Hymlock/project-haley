import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_working_bar.dart';

void main() {
  testWidgets('shows a measured bar while a job runs and nothing afterwards', (tester) async {
    Map<String, Object?> state = {'title': 'Making your picture', 'text': 'Step 2 of 4', 'done': 2, 'total': 4, 'seconds': 75};
    await tester.pumpWidget(MaterialApp(home: Stack(children: [HaleyWorkingBar(read: () async => state)])));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Making your picture · Step 2 of 4 · 1 min 15 s'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, 0.5);
    expect(HaleyWorkingBar.room.value, greaterThan(20), reason: 'the page moves down by the strip');
    expect(tester.takeException(), isNull);
    state = {'title': 'Making your sound', 'text': '', 'done': 0, 'total': 0, 'seconds': 3};
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, isNull);
    state = {};
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(HaleyWorkingBar.room.value, 0);
  });
}
