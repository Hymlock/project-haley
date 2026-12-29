import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_motion.dart';

void main() {
  Widget list(List<String> items, {bool still = false}) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: Scaffold(body: HaleyMovingList(items: items, id: (i) => i, line: (_, i) => SizedBox(height: 50, child: Text(i)))),
        ),
      );

  testWidgets('a line taken away closes up, and one put back is there again', (t) async {
    await t.pumpWidget(list(['a', 'b', 'c']));
    await t.pumpAndSettle();
    final at = t.getTopLeft(find.text('c')).dy;
    await t.pumpWidget(list(['a', 'c']));
    await t.pump(const Duration(milliseconds: 100));
    final moving = t.getTopLeft(find.text('c')).dy;
    expect(moving, lessThan(at));
    expect(moving, greaterThan(at - 50));
    await t.pumpWidget(list(['a', 'b', 'c']));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('c')).dy, at);
    await t.pumpWidget(list(['a', 'c']));
    await t.pumpAndSettle();
    expect(find.text('b'), findsNothing);
    expect(t.getTopLeft(find.text('c')).dy, at - 50);
  });

  testWidgets('with reduced motion nothing moves', (t) async {
    await t.pumpWidget(list(['a', 'b'], still: true));
    await t.pumpWidget(list(['b'], still: true));
    await t.pump();
    await t.pump();
    expect(find.text('a'), findsNothing);
  });
}
