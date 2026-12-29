import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/widgets/haley_picture_board_overlay.dart';

// Card docking on the card layer (owner, Dec 7). The widget under test is the one card layer
// both engines draw: inside Haley (app.dart) and over other apps (HaleyCardHost).
void main() {
  // A 1x1 transparent PNG.
  final png = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ]);
  Uint8List pic(int n) => Uint8List.fromList([...png, n]);

  late HaleyPictureBoard board;

  // Docking is on purpose (owner, Dec 10): the card is carried to the place and held still
  // there for a second before it is let go.
  Future<void> dragHold(WidgetTester tester, Finder what, Offset by) async {
    final g = await tester.startGesture(tester.getCenter(what));
    await g.moveBy(Offset(by.dx / 4, by.dy / 4));
    await tester.pump();
    await g.moveBy(Offset(by.dx * 3 / 4, by.dy * 3 / 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    await g.up();
  }

  setUp(() {
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
  });

  Future<void> pumpLayer(WidgetTester tester, {Key? key}) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Material(type: MaterialType.transparency, child: HaleyPictureBoardOverlay(key: key, board: board, attach: false)),
    ));
    await tester.pumpAndSettle();
  }

  PictureCard card(int n) => board.inOrder[n - 1];
  Finder title(String label) => find.text(label);
  Finder imageOf(PictureCard c) => find.byWidgetPredicate((w) => w is Image && w.image is MemoryImage && identical((w.image as MemoryImage).bytes, c.bytes));

  testWidgets('each close control identifies and dismisses just its card', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    final first = card(1);
    final second = card(2);
    board.dock(first, DockEdge.left, along: 0.1);
    await pumpLayer(tester);

    expect(find.byTooltip('Close card 1'), findsOneWidget);
    expect(find.byTooltip('Close card 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Close card 1'));
    await tester.pumpAndSettle();
    expect(board.inOrder.map((c) => c.id), [second.id]);
    expect(title('Beta'), findsOneWidget);
    expect(find.byTooltip('Close card 1'), findsOneWidget);
    expect(find.byTooltip('Close card 2'), findsNothing);
  });

  testWidgets('a card dragged against the left edge docks there and folds to its title', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    await pumpLayer(tester);
    expect(imageOf(card(2)), findsOneWidget);

    await dragHold(tester, title('Beta'), const Offset(-380, 0));
    await tester.pumpAndSettle();

    final d = board.dockOf(card(2));
    expect(d, isNotNull);
    expect(d!.edge, DockEdge.left);
    expect(card(2).minimized, isTrue);
    expect(title('Beta'), findsOneWidget);
    expect(imageOf(card(2)), findsNothing, reason: 'folded to its title');
    expect(find.byIcon(Icons.drag_indicator), findsOneWidget, reason: 'the dock has one grip');
    expect(tester.getTopLeft(find.byKey(ValueKey('dock-${card(2).id}'))).dx, 0);
  });

  testWidgets('a card dragged onto a dock joins it, under the first, and folds', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta'), (bytes: pic(3), label: 'Gamma')]);
    board.arrange(BoardLayout.grid);
    board.dock(card(1), DockEdge.left, along: 0.7);
    await pumpLayer(tester);

    // Pick the card up, then carry its title onto the dock's title and let go.
    final g = await tester.startGesture(tester.getCenter(title('Gamma')));
    await g.moveBy(const Offset(0, 40));
    await tester.pump();
    await g.moveBy(tester.getCenter(title('Alpha')) - tester.getCenter(title('Gamma')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    await g.up();
    await tester.pumpAndSettle();

    final d = board.dockOf(card(1))!;
    expect(d.ids, [card(1).id, card(3).id]);
    expect(card(3).minimized, isTrue);
    expect(tester.getTopLeft(title('Gamma')).dy, greaterThan(tester.getTopLeft(title('Alpha')).dy));
    expect(find.byIcon(Icons.drag_indicator), findsOneWidget, reason: 'one dock, one grip');
  });

  testWidgets('tapping a docked title opens it in place and tapping again folds it', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha')]);
    board.dock(card(1), DockEdge.right, along: 0.2);
    await pumpLayer(tester);
    expect(imageOf(card(1)), findsNothing);

    await tester.tap(title('Alpha'));
    await tester.pumpAndSettle();
    expect(card(1).minimized, isFalse);
    expect(board.isDocked(card(1)), isTrue);
    expect(imageOf(card(1)), findsOneWidget);
    expect(tester.getTopRight(find.byKey(ValueKey('dock-${card(1).id}'))).dx, 400);

    await tester.tap(find.byIcon(Icons.unfold_less));
    await tester.pumpAndSettle();
    expect(card(1).minimized, isTrue);
    expect(imageOf(card(1)), findsNothing);
  });

  testWidgets('dragging the grip moves the whole dock as one', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta'), (bytes: pic(3), label: 'Gamma')]);
    final d = board.dock(card(1), DockEdge.left, along: 0.1);
    board.join(card(2), d);
    board.join(card(3), d);
    await pumpLayer(tester);
    final before = [for (final l in ['Alpha', 'Beta', 'Gamma']) tester.getTopLeft(title(l))];

    // Mid-drag the cards follow together.
    final g = await tester.startGesture(tester.getCenter(find.byIcon(Icons.drag_indicator)));
    await g.moveBy(const Offset(0, 20));
    await g.moveBy(const Offset(0, 180));
    await tester.pump();
    final during = [for (final l in ['Alpha', 'Beta', 'Gamma']) tester.getTopLeft(title(l))];
    for (var i = 0; i < 3; i++) {
      expect(during[i].dy - before[i].dy, closeTo(during[0].dy - before[0].dy, 0.5));
      expect(during[i].dy, greaterThan(before[i].dy));
    }
    await g.up();
    await tester.pumpAndSettle();

    expect(board.docks, [d]);
    expect(d.edge, DockEdge.left);
    expect(d.along, greaterThan(0.25));
    final after = [for (final l in ['Alpha', 'Beta', 'Gamma']) tester.getTopLeft(title(l))];
    for (var i = 1; i < 3; i++) {
      expect(after[i].dy - after[0].dy, closeTo(before[i].dy - before[0].dy, 0.5), reason: 'kept together, in order');
    }

    // Across the screen it docks on the right edge, still as one.
    await tester.drag(find.byIcon(Icons.drag_indicator), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(d.edge, DockEdge.right);
    expect(d.ids, hasLength(3));
    expect(tester.getTopRight(find.byKey(ValueKey('dock-${d.head}'))).dx, 400);
  });

  testWidgets('a docked card dragged clear leaves the dock and opens; the rest stay', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    final d = board.dock(card(1), DockEdge.left, along: 0.1);
    board.join(card(2), d);
    await pumpLayer(tester);

    await tester.drag(title('Beta'), const Offset(150, 300));
    await tester.pumpAndSettle();
    expect(board.isDocked(card(2)), isFalse);
    expect(card(2).minimized, isFalse);
    expect(imageOf(card(2)), findsOneWidget);
    expect(d.ids, [card(1).id]);
  });

  testWidgets('a small nudge on a docked card keeps it on its dock', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha')]);
    final d = board.dock(card(1), DockEdge.left, along: 0.3);
    await pumpLayer(tester);
    await tester.drag(title('Alpha'), const Offset(20, 0));
    await tester.pumpAndSettle();
    expect(board.dockOf(card(1)), same(d));
    expect(card(1).minimized, isTrue);
  });

  testWidgets('closing a docked card takes it off the dock', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    final d = board.dock(card(1), DockEdge.top, along: 0.1);
    board.join(card(2), d);
    await pumpLayer(tester);
    await tester.tap(find.descendant(of: find.byKey(ValueKey('dock-${d.head}')), matching: find.byIcon(Icons.close)).first);
    await tester.pumpAndSettle();
    expect(board.cards.value, hasLength(1));
    expect(board.docks.single.ids, [board.inOrder.single.id]);
    expect(find.byIcon(Icons.drag_indicator), findsOneWidget, reason: 'the grip moves to the next card');
  });

  testWidgets('a fresh card layer on the same board shows the same docks (the wake panel draws this board too)', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    await pumpLayer(tester, key: const ValueKey('in-app'));
    await dragHold(tester, title('Alpha'), const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(board.isDocked(card(1)), isTrue);

    await tester.pumpWidget(const SizedBox());
    await pumpLayer(tester, key: const ValueKey('wake-panel'));
    expect(imageOf(card(1)), findsNothing);
    expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
    expect(imageOf(card(2)), findsOneWidget);
  });

  testWidgets("a pause in the middle of the screen doesn't dock, also for a big picture", (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    for (final scale in [1.0, 2.2]) {
      board.zoom(card(2), scale);
      await pumpLayer(tester);
      final from = tester.getCenter(title('Beta'));
      final g = await tester.startGesture(from);
      await g.moveBy(const Offset(30, 30));
      await tester.pump();
      await g.moveTo(const Offset(200, 400));
      await tester.pump(const Duration(seconds: 3));
      await g.moveBy(const Offset(3, 3));
      await tester.pump(const Duration(seconds: 3));
      await g.up();
      await tester.pumpAndSettle();
      expect(board.docks, isEmpty, reason: 'scale $scale');
    }
  });

  testWidgets('moving along the edge starts the hold again', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    await pumpLayer(tester);
    final g = await tester.startGesture(tester.getCenter(title('Beta')));
    await g.moveBy(const Offset(-100, 0));
    await tester.pump();
    await g.moveBy(const Offset(-280, 0));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 700));
      await g.moveBy(const Offset(0, 20));
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(board.docks, isEmpty);
  });

  testWidgets('a card let go at the edge without holding stays where it was dropped; messy table never docks', (tester) async {
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta')]);
    await pumpLayer(tester);
    final g = await tester.startGesture(tester.getCenter(title('Beta')));
    await g.moveBy(const Offset(-100, 0));
    await tester.pump();
    await g.moveBy(const Offset(-280, 0));
    await tester.pump(const Duration(milliseconds: 800));
    await g.up();
    await tester.pumpAndSettle();
    expect(board.docks, isEmpty, reason: 'no hold, no dock');
    board.autoDock = false;
    await dragHold(tester, title('Alpha'), const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(board.docks, isEmpty, reason: 'messy table');
    expect(board.answer('turn off messy table'), isNotNull);
  });
}
