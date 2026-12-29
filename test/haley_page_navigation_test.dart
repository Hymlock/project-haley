import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/haley_app_pages.dart';
import 'package:private_agent/services/haley_app_control.dart';

Widget page(String title) => Scaffold(appBar: AppBar(title: Text(title)));

void main() {
  testWidgets('a named destination goes back to the page that opened it',
      (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: page('Home')));
    expect(pushHaleyPage(nav.currentState!, AppPage.settings, page('Settings')),
        isTrue);
    await tester.pumpAndSettle();
    expect(pushHaleyPage(nav.currentState!, AppPage.voice, page('Local voice')),
        isTrue);
    await tester.pumpAndSettle();

    // Ask for the current screen again: no duplicate Back step.
    expect(pushHaleyPage(nav.currentState!, AppPage.voice, page('Duplicate')),
        isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Local voice'), findsOneWidget);
    expect(find.text('Duplicate'), findsNothing);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('a request cannot hide or dismiss a pending dialog',
      (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: page('Home')));
    final pending = showDialog<bool>(
      context: tester.element(find.text('Home')),
      builder: (context) => AlertDialog(
        title: const Text('Pending choice'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Keep'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(pushHaleyPage(nav.currentState!, AppPage.voice, page('Local voice')),
        isFalse);
    await tester.pumpAndSettle();
    expect(find.text('Pending choice'), findsOneWidget);
    expect(find.text('Local voice'), findsNothing);
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(await pending, isTrue);
  });
}