import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_place.dart';

/// A page that, like several of Haley's, shows a spinner while it reads again.
class _Page extends StatefulWidget {
  const _Page();
  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  bool busy = false;
  String title = 'Settings';
  @override
  Widget build(BuildContext context) => Scaffold(
        body: busy
            ? const Center(child: CircularProgressIndicator())
            : ListView.builder(itemCount: 200, itemBuilder: (_, i) => SizedBox(height: 30.0 + i % 7, child: Text(i == 0 ? title : 'Row $i'))),
      );
}

void main() {
  Future<void> pump(WidgetTester t) => t.pumpWidget(MaterialApp(builder: (_, child) => HaleyPlace(child: child!), home: const _Page()));
  double at(WidgetTester t) => t.state<ScrollableState>(find.byType(Scrollable)).position.pixels;

  Future<void> reload(WidgetTester t, {String? title}) async {
    final s = t.state<_PageState>(find.byType(_Page));
    // ignore: invalid_use_of_protected_member
    s.setState(() => s.busy = true);
    await t.pump();
    expect(find.byType(Scrollable), findsNothing);
    // ignore: invalid_use_of_protected_member
    s.setState(() {
      s.busy = false;
      if (title != null) s.title = title;
    });
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('a page that reads itself again comes back where it was', (t) async {
    await pump(t);
    await t.drag(find.byType(ListView), const Offset(0, -1800));
    await t.pumpAndSettle();
    final was = at(t);
    expect(was, greaterThan(1000));
    await reload(t);
    expect(at(t), closeTo(was, 1));
    await reload(t);
    expect(at(t), closeTo(was, 1));
  });

  testWidgets('another list in the same spot starts at its top', (t) async {
    await pump(t);
    await t.drag(find.byType(ListView), const Offset(0, -900));
    await t.pumpAndSettle();
    await reload(t, title: 'Step two');
    expect(at(t), 0);
  });

  testWidgets('a page opened afresh starts at its top, and the one under it stays put', (t) async {
    await pump(t);
    await t.drag(find.byType(ListView), const Offset(0, -900));
    await t.pumpAndSettle();
    final was = at(t);
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    nav.push(MaterialPageRoute<void>(builder: (_) => const _Page()));
    await t.pumpAndSettle();
    expect(at(t), 0);
    await t.drag(find.byType(ListView).last, const Offset(0, -300));
    await t.pumpAndSettle();
    nav.pop();
    await t.pumpAndSettle();
    expect(at(t), closeTo(was, 1));
  });
}
