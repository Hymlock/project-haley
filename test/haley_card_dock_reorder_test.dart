import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/widgets/haley_picture_board_overlay.dart';

// Reordering a dock by dragging (owner, Dec 8: "It's got to be good"): the others slide apart
// to open the gap, the dragged title is lifted with a shadow, each new place ticks, the drop
// glides into place, and dragging off the dock takes the card off it. One card layer draws
// this inside Haley and over other apps alike.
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
  late List<String> ticks;
  late List<String> panel;

  setUp(() {
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    ticks = [];
    panel = [];
  });

  PictureCard card(int n) => board.inOrder[n - 1];
  List<String> dockOrder() => [for (final c in board.dockCards(board.dockOf(card(1)) ?? board.docks.first)) c.label];

  /// Three titles on a left dock: Alpha, Beta, Gamma.
  Future<void> pumpDock(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') ticks.add('${call.arguments}');
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('haley/card_host'), (call) async {
      panel.add(call.method);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(const MethodChannel('haley/card_host'), null);
    });
    board.add([(bytes: pic(1), label: 'Alpha'), (bytes: pic(2), label: 'Beta'), (bytes: pic(3), label: 'Gamma')]);
    final d = board.dock(card(1), DockEdge.left, along: 0.2);
    board.join(card(2), d);
    board.join(card(3), d);
    for (final c in board.inOrder) {
      if (!c.minimized) board.minimize(c);
    }
    await tester.pumpWidget(MaterialApp(
      home: Material(type: MaterialType.transparency, child: HaleyPictureBoardOverlay(board: board, attach: false)),
    ));
    await tester.pumpAndSettle();
    expect(dockOrder(), ['Alpha', 'Beta', 'Gamma']);
  }

  Rect face(WidgetTester tester, int id) => tester.getRect(find.byKey(ValueKey('card-face-$id')));
  double blur(WidgetTester tester, String key) => (tester.widget<Container>(find.byKey(ValueKey(key))).decoration! as BoxDecoration).boxShadow!.first.blurRadius;
  double topOf(WidgetTester tester, String label) => tester.getTopLeft(find.text(label).first).dy;

  testWidgets('dragging the top title down: the next slides up to open the gap, the dragged one lifts, each place ticks', (tester) async {
    await pumpDock(tester);
    final a = face(tester, card(1).id), b = face(tester, card(2).id), cc = face(tester, card(3).id);
    final h = a.height;
    expect(b.top, moreOrLessEquals(a.bottom, epsilon: 1));

    final g = await tester.startGesture(tester.getCenter(find.text('Alpha')));
    await g.moveBy(const Offset(0, 20));
    await tester.pump();
    expect(find.byKey(ValueKey('card-face-lifted-${card(1).id}')), findsOneWidget, reason: 'the title is lifted');
    expect(blur(tester, 'card-face-lifted-${card(1).id}'), greaterThan(blur(tester, 'card-face-${card(2).id}')), reason: 'a lifted shadow');
    expect(ticks, isEmpty, reason: 'still in its own place');

    // Past Beta's middle: Beta slides up into the gap Alpha left.
    await g.moveBy(Offset(0, h));
    await tester.pump();
    expect(ticks, ['HapticFeedbackType.selectionClick']);
    expect(panel, ['tick'], reason: 'over other apps the panel vibrates for the card layer');
    await tester.pump(const Duration(milliseconds: 60));
    final mid = face(tester, card(2).id).top;
    expect(mid, lessThan(b.top - 0.5));
    expect(mid, greaterThan(a.top + 0.5), reason: 'sliding, not jumping');
    await tester.pump(const Duration(milliseconds: 200));
    expect(face(tester, card(2).id).top, moreOrLessEquals(a.top, epsilon: 0.5), reason: 'Beta has moved up a place');
    expect(face(tester, card(3).id).top, moreOrLessEquals(cc.top, epsilon: 0.5), reason: 'Gamma stays');

    // Past Gamma too: a second tick, Gamma slides up.
    await g.moveBy(Offset(0, h));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ticks.length, 2);
    expect(face(tester, card(3).id).top, moreOrLessEquals(b.top, epsilon: 0.5));

    // Back between them: Gamma returns, a third tick.
    await g.moveBy(Offset(0, -h));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ticks.length, 3);
    expect(face(tester, card(3).id).top, moreOrLessEquals(cc.top, epsilon: 0.5));

    // Let go: the order changes at once, and the lifted title glides into the gap.
    final lifted = tester.getTopLeft(find.byKey(const ValueKey('dock-lifted'))).dy;
    await g.up();
    await tester.pump();
    expect(dockOrder(), ['Beta', 'Alpha', 'Gamma']);
    await tester.pump(const Duration(milliseconds: 60));
    final gliding = tester.getTopLeft(find.byKey(const ValueKey('dock-lifted'))).dy;
    expect(gliding, lessThan(lifted));
    expect(gliding, greaterThan(b.top - 1));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('dock-lifted')), findsNothing, reason: 'landed');
    expect(face(tester, card(1).id).top, moreOrLessEquals(b.top, epsilon: 0.5));
    expect(face(tester, card(2).id).top, moreOrLessEquals(a.top, epsilon: 0.5));
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.byIcon(Icons.drag_indicator), findsOneWidget, reason: 'the grip goes with the new first card');
    expect(board.dockOf(card(2))!.head, card(2).id);
  });

  testWidgets('dragging the last title to the top', (tester) async {
    await pumpDock(tester);
    final a = face(tester, card(1).id);
    await tester.drag(find.text('Gamma'), Offset(0, -(a.height * 2 + 4)));
    await tester.pumpAndSettle();
    expect(dockOrder(), ['Gamma', 'Alpha', 'Beta']);
    expect(face(tester, card(3).id).top, moreOrLessEquals(a.top, epsilon: 0.5));
    expect(ticks, isNotEmpty, reason: 'a tick for the new place');
  });

  testWidgets('let go in its own place: nothing changes', (tester) async {
    await pumpDock(tester);
    final b = face(tester, card(2).id);
    await tester.drag(find.text('Beta'), const Offset(26, 4));
    await tester.pumpAndSettle();
    expect(dockOrder(), ['Alpha', 'Beta', 'Gamma']);
    expect(face(tester, card(2).id), b);
    expect(ticks, isEmpty);
  });

  testWidgets('dragging a title off the dock takes it off: no gap opens, it floats', (tester) async {
    await pumpDock(tester);
    final a = face(tester, card(1).id), cc = face(tester, card(3).id);
    final g = await tester.startGesture(tester.getCenter(find.text('Beta')));
    await g.moveBy(const Offset(10, 0));
    await tester.pump();
    await g.moveBy(const Offset(130, 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(ticks.length, 1, reason: 'leaving the dock ticks');
    expect(face(tester, card(3).id).top, moreOrLessEquals(cc.top, epsilon: 0.5), reason: 'off the dock nobody steps aside');
    expect(face(tester, card(1).id).top, moreOrLessEquals(a.top, epsilon: 0.5));
    await g.up();
    await tester.pumpAndSettle();
    expect(board.isDocked(card(2)), isFalse);
    expect(board.dockOf(card(1))!.ids, [card(1).id, card(3).id]);
    expect(find.byKey(const ValueKey('dock-lifted')), findsNothing);
  });

  testWidgets('a small drag sideways off the column but still on the dock does not undock', (tester) async {
    await pumpDock(tester);
    await tester.drag(find.text('Beta'), const Offset(30, 0));
    await tester.pumpAndSettle();
    expect(dockOrder(), ['Alpha', 'Beta', 'Gamma']);
  });

  testWidgets('a fresh card layer (the other engine) draws the new order', (tester) async {
    await pumpDock(tester);
    board.moveInDock(card(3), 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(
      home: Material(type: MaterialType.transparency, child: HaleyPictureBoardOverlay(board: board, attach: false)),
    ));
    await tester.pumpAndSettle();
    expect(topOf(tester, 'Gamma'), lessThan(topOf(tester, 'Alpha')));
    expect(topOf(tester, 'Alpha'), lessThan(topOf(tester, 'Beta')));
  });
}
