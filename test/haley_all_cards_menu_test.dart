import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/app.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/widgets/haley_picture_board_overlay.dart';
import 'package:private_agent/widgets/haley_picture_viewer.dart';

// The All cards section of the hold menu (owner, Dec 8): compact (Close all, Dock all with an
// edge picker, Undock all only while something is docked, one Organize row with a flyout),
// on the one card layer both engines draw.
void main() {
  final png = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ]);
  Uint8List pic(int n) => Uint8List.fromList([...png, n]);

  late HaleyPictureBoard board;
  late List<Map<Object?, Object?>> panel;

  setUp(() {
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    panel = [];
  });

  Future<void> pumpLayer(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // What HaleyCardHost passes on to the wake panel.
    board.onAllCards = (act, edge, layout) => panel.add({'act': act.name, 'edge': edge.name, 'layout': layout.name});
    addTearDown(() {
      HaleyPictureActions.tableItems = null;
      HaleyPictureActions.tableTail = null;
      HaleyPictureActions.allCards = null;
    });
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta'), (bytes: pic(3), label: 'Gamma')]);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: PrivateAgentApp.navigatorKey,
      theme: ThemeData.dark(useMaterial3: true),
      home: Material(type: MaterialType.transparency, child: HaleyPictureBoardOverlay(board: board, attach: false)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> hold(WidgetTester tester, String label) async {
    await tester.longPress(find.text(label));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('all-cards')), findsOneWidget);
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  PictureCard card(int n) => board.inOrder[n - 1];

  testWidgets('the section is compact: three rows and an edge picker, the layouts behind Organize', (tester) async {
    await pumpLayer(tester);
    await hold(tester, 'Alpha');
    final rows = [
      for (final t in tester.widgetList<ListTile>(find.descendant(of: find.byKey(const ValueKey('all-cards')), matching: find.byType(ListTile))))
        (t.title as Text).data,
    ];
    expect(rows, ['Close all', 'Dock all', 'Organize']);
    expect(find.text('ALL CARDS · 3'), findsOneWidget);
    for (final e in ['left', 'top', 'right', 'bottom']) {
      expect(find.byKey(ValueKey('all-dock-$e')), findsOneWidget);
    }
    expect(find.text('By type'), findsNothing, reason: 'the layouts are in the flyout, not the menu');
    expect(find.text('Undock all'), findsNothing, reason: 'nothing is docked');

    await tapKey(tester, 'all-organize');
    for (final l in BoardLayout.values) {
      expect(find.byKey(ValueKey('organize-${l.name}')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('all-cards')), findsOneWidget, reason: 'the flyout opens beside the menu');
    final flyout = tester.getRect(find.byKey(const ValueKey('organize-grid')));
    final row = tester.getRect(find.byKey(const ValueKey('all-organize')));
    expect(flyout.right, lessThanOrEqualTo(400));
    final last = tester.getRect(find.byKey(const ValueKey('organize-byTime')));
    expect(flyout.top, lessThanOrEqualTo(row.bottom), reason: 'beside its row');
    expect(last.bottom, greaterThanOrEqualTo(row.top), reason: 'beside its row');
  });

  testWidgets('Organize > By time: the menu closes, the newest is first, and the panel hears it', (tester) async {
    await pumpLayer(tester);
    await hold(tester, 'Beta');
    await tapKey(tester, 'all-organize');
    await tapKey(tester, 'organize-byTime');
    expect(find.byKey(const ValueKey('all-cards')), findsNothing, reason: 'the menu has closed');
    expect(card(3).pos, const Offset(0.03, 0.08));
    expect(tester.getTopLeft(find.text('Gamma')).dy, lessThan(tester.getTopLeft(find.text('Alpha')).dy));
    expect(panel, [
      {'act': 'organize', 'edge': 'left', 'layout': 'byTime'},
    ]);
  });

  testWidgets('Dock all goes left; the edge picker docks elsewhere; Undock all shows once docked', (tester) async {
    await pumpLayer(tester);
    await hold(tester, 'Alpha');
    await tapKey(tester, 'all-dock');
    expect(board.docks.single.edge, DockEdge.left);
    expect(board.docks.single.ids.length, 3);
    expect(tester.getTopLeft(find.byKey(ValueKey('dock-${board.docks.single.head}'))).dx, 0);

    await hold(tester, 'Beta');
    expect(find.text('Undock all'), findsOneWidget);
    await tapKey(tester, 'all-dock-right');
    expect(board.docks.single.edge, DockEdge.right);

    await hold(tester, 'Gamma');
    await tapKey(tester, 'all-undock');
    expect(board.docks, isEmpty);
    expect(panel.map((m) => m['act']), ['dock', 'dock', 'undock']);
    expect(panel[1]['edge'], 'right');
  });

  testWidgets('Close all empties the table', (tester) async {
    await pumpLayer(tester);
    await hold(tester, 'Gamma');
    await tapKey(tester, 'all-close');
    expect(board.showing, isFalse);
    expect(find.text('Alpha'), findsNothing);
    expect(panel.single['act'], 'close');
  });

  testWidgets('Files hold uses the shared card menu with Open in Files first', (tester) async {
    await pumpLayer(tester);
    board.showFiles('Download');
    final files = board.cards.value.singleWhere((c) => c.filesPath != null);
    board.minimize(files);
    await tester.pumpAndSettle();
    await hold(tester, 'Files');
    final labels = tester.widgetList<ListTile>(find.byType(ListTile))
        .map((t) => (t.title as Text).data).toList();
    expect(labels.first, 'Open in Files');
    expect(labels, containsAll(['Bring to front', 'Send to back', 'Reset size', 'Undock', 'Take off the table', 'Close all', 'Dock all', 'Organize']));
    expect(labels, isNot(contains('Save to device')));
    expect(labels, isNot(contains('Edit')));
    await tester.ensureVisible(find.text('Take off the table'));
    await tester.tap(find.text('Take off the table'));
    await tester.pumpAndSettle();
    expect(board.cards.value, isNot(contains(files)));
    expect(board.cards.value.length, 3);
  });

  testWidgets('a picture menu with no cards on the table has no All cards section', (tester) async {
    await pumpLayer(tester);
    board.closeAll();
    await tester.pumpAndSettle();
    final nav = PrivateAgentApp.navigatorKey.currentContext!;
    HaleyPictureActions.menu(nav, [pic(9)], 0);
    await tester.pumpAndSettle();
    expect(find.text('Save to device'), findsOneWidget);
    expect(find.byKey(const ValueKey('all-cards')), findsNothing);
  });
}
