import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_skill_book.dart';

// Card docking in the shared card model (owner, Dec 7): the same board serves the app and
// the wake panel's card layer, so these rules hold on both engines.
void main() {
  late HaleyPictureBoard board;
  Uint8List px(int n) => Uint8List.fromList([n, n, n]);

  setUp(() {
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    board.add([(bytes: px(1), label: 'A'), (bytes: px(2), label: 'B'), (bytes: px(3), label: 'C')]);
  });

  PictureCard card(int n) => board.inOrder[n - 1];
  Rect at(double l, double t) => Rect.fromLTWH(l, t, 0.44, 0.3);

  test('a card let go against an edge docks there, folded to its title', () {
    board.drop(card(2), at(-0.1, 0.4));
    final d = board.dockOf(card(2))!;
    expect(d.edge, DockEdge.left);
    expect(d.along, closeTo(0.4, 1e-9));
    expect(card(2).minimized, isTrue);

    board.drop(card(3), at(0.6, 0.2)); // right edge: 0.6 + 0.44 > 1
    expect(board.dockOf(card(3))!.edge, DockEdge.right);
    expect(board.docks, hasLength(2));
  });

  test('top and bottom edges dock too; the middle of the screen does not', () {
    board.drop(card(1), at(0.3, 0.01));
    expect(board.dockOf(card(1))!.edge, DockEdge.top);
    expect(board.dockOf(card(1))!.along, closeTo(0.3, 1e-9));
    board.drop(card(2), at(0.3, 0.72));
    expect(board.dockOf(card(2))!.edge, DockEdge.bottom);
    board.drop(card(3), at(0.3, 0.3));
    expect(board.isDocked(card(3)), isFalse);
    expect(board.screenOf(card(3)).topLeft.dx, closeTo(0.3, 1e-9));
    expect(board.screenOf(card(3)).topLeft.dy, closeTo(0.3, 1e-9));
    expect(card(3).minimized, isFalse);
  });

  test('a card let go on a dock joins it, last, folded', () {
    final d = board.dock(card(1), DockEdge.left, along: 0.2);
    final dockRect = const Rect.fromLTWH(0, 0.2, 0.44, 0.05);
    board.drop(card(3), at(0.1, 0.15), groups: {d.head: dockRect});
    expect(board.dockOf(card(3)), same(d));
    expect(d.ids, [card(1).id, card(3).id]);
    expect(card(3).minimized, isTrue);
    expect(board.docks, hasLength(1));
  });

  test('a docked card let go on its own dock stays; pulled clear it floats open', () {
    final d = board.dock(card(1), DockEdge.left, along: 0.2);
    board.join(card(2), d);
    final dockRect = const Rect.fromLTWH(0, 0.2, 0.44, 0.1);
    board.drop(card(2), const Rect.fromLTWH(0.02, 0.22, 0.44, 0.05), groups: {d.head: dockRect});
    expect(d.ids, [card(1).id, card(2).id]);

    board.drop(card(2), const Rect.fromLTWH(0.4, 0.6, 0.44, 0.05), groups: {d.head: dockRect});
    expect(board.isDocked(card(2)), isFalse);
    expect(card(2).minimized, isFalse);
    expect(board.screenOf(card(2)).left, closeTo(0.4, 1e-9));
    expect(board.screenOf(card(2)).top, closeTo(0.6, 1e-9));
    expect(d.ids, [card(1).id]);
  });

  test('the dock moves as one, to the edge nearest where it was let go', () {
    final d = board.dock(card(1), DockEdge.left, along: 0.1);
    board.join(card(2), d);
    board.join(card(3), d);
    board.moveGroup(d, const Rect.fromLTWH(0.5, 0.5, 0.44, 0.15));
    expect(board.docks, [d]);
    expect(d.edge, DockEdge.right);
    expect(d.along, closeTo(0.5, 1e-9));
    for (final c in board.inOrder) {
      expect(board.dockOf(c), same(d));
    }
    board.moveGroup(d, const Rect.fromLTWH(0.2, 0.9, 0.44, 0.08));
    expect(d.edge, DockEdge.bottom);
    expect(d.along, closeTo(0.2, 1e-9));
  });

  test('a dock let go on another dock becomes one with it', () {
    final a = board.dock(card(1), DockEdge.left, along: 0.1);
    final b = board.dock(card(2), DockEdge.right, along: 0.5);
    board.join(card(3), b);
    board.moveGroup(b, const Rect.fromLTWH(0.0, 0.1, 0.44, 0.1), groups: {a.head: const Rect.fromLTWH(0, 0.1, 0.44, 0.05)});
    expect(board.docks, [a]);
    expect(a.ids, [card(1).id, card(2).id, card(3).id]);
  });

  test('closing the first card hands the grip to the next; an empty dock goes away', () {
    final d = board.dock(card(1), DockEdge.left);
    board.join(card(2), d);
    board.close(card(1));
    expect(d.head, board.inOrder.first.id);
    board.close(board.inOrder.first);
    expect(board.docks, isEmpty);
  });

  test('loose cards make room for a new dock once; folding and opening never moves them again', () {
    card(2).pos = const Offset(0.05, 0.1); // under the coming dock
    card(3).pos = const Offset(0.5, 0.6);
    final d = board.dock(card(1), DockEdge.left, along: 0.05);
    final moved = (card(3).pos, card(3).scale);
    for (var i = 0; i < 2; i++) {
      board.restore(card(1));
      board.toggleMinimized(card(1));
    }
    expect((card(3).pos, card(3).scale), moved);
    card(2).pos = const Offset(0.0, 0.05); // the owner puts one over the dock: it stays
    board.toggleMinimized(card(1));
    expect(card(2).pos, const Offset(0.0, 0.05));
    expect(board.dockOf(card(1)), same(d));
  });

  test('fold and open; folding a loose card docks it on its nearest edge', () {
    final d = board.dock(card(1), DockEdge.left);
    board.restore(card(1));
    expect(card(1).minimized, isFalse);
    expect(board.dockOf(card(1)), same(d));
    board.toggleMinimized(card(1));
    expect(card(1).minimized, isTrue);

    card(3).pos = const Offset(0.5, 0.4);
    board.minimize(card(3));
    expect(board.dockOf(card(3))!.edge, DockEdge.right);
    expect(card(3).minimized, isTrue);
  });

  test('showing a folded picture again opens it on its dock', () {
    board.dock(card(2), DockEdge.left);
    board.show(px(2), 'B');
    expect(card(2).minimized, isFalse);
    expect(board.isDocked(card(2)), isTrue);
    expect(board.cards.value, hasLength(3));
  });

  test('layouts and close all clear the docks', () {
    board.dockAll(DockEdge.top);
    expect(board.docks.single.ids, hasLength(3));
    board.arrange(BoardLayout.grid);
    expect(board.docks, isEmpty);
    expect(board.inOrder.every((c) => !c.minimized), isTrue);
    board.dockAll(DockEdge.left);
    board.closeAll();
    expect(board.docks, isEmpty);
  });

  test('every dock change tells the card layers (both engines listen to the same list)', () {
    var told = 0;
    board.cards.addListener(() => told++);
    final d = board.dock(card(1), DockEdge.left);
    board.join(card(2), d);
    board.restore(card(2));
    board.moveGroup(d, const Rect.fromLTWH(0.6, 0.3, 0.44, 0.1));
    board.undock(card(2));
    expect(told, greaterThanOrEqualTo(5));
  });

  test('docking by voice: dock, fold, open, undock (same words on both engines)', () async {
    expect(board.wants('dock the second one on the left'), isTrue);
    expect(await board.answer('dock the second one on the left'), 'Docked picture 2 on the left.');
    expect(board.dockOf(card(2))!.edge, DockEdge.left);
    expect(card(2).minimized, isTrue);

    expect(await board.answer('unfold the second one'), 'Picture 2 is open on its dock.');
    expect(card(2).minimized, isFalse);
    expect(await board.answer('fold the second one'), 'Picture 2 is folded to its title on the left.');
    expect(card(2).minimized, isTrue);
    // Everyday words (sweep, Dec 8).
    expect(board.wants('bring back the second one'), isTrue);
    expect(await board.answer('bring back the second one'), 'Picture 2 is open on its dock.');
    expect(await board.answer('fold the second one'), 'Picture 2 is folded to its title on the left.');
    expect(board.wants('move the third card to the right'), isTrue);
    expect(await board.answer('move the third card to the right'), 'Docked picture 3 on the right.');
    expect(await board.answer('undock the third one'), 'Undocked picture 3.');
    final front = board.front!;
    expect(await board.answer('move the card to the left'), 'Docked picture ${board.inOrder.indexOf(front) + 1} on the left.');
    board.undock(front);

    card(3).pos = const Offset(0.5, 0.5);
    expect(await board.answer('minimize the third one'), 'Picture 3 is folded to its title on the right.');
    expect(await board.answer('dock the first one on the left'), 'Docked picture 1 on the left.');
    expect(board.dockOf(card(1)), same(board.dockOf(card(2))), reason: 'joins the dock already on that edge');

    expect(await board.answer('undock the first one'), 'Undocked picture 1.');
    expect(board.isDocked(card(1)), isFalse);
    expect(await board.answer('undock the first one'), 'Picture 1 is not docked.');
    expect(await board.answer('dock them at the top'), 'Docked them at the top.');
    expect(board.docks.where((d) => d.edge == DockEdge.top).single.ids, hasLength(3));
    expect(await board.answer('undock them'), 'Undocked them.');
    expect(board.docks, isEmpty);
  });

  test('only a covered loose card moves; repeated dock changes preserve other cards', () {
    final covered = card(1)..pos = const Offset(0.05, 0.12)..scale = 1.1;
    final far = card(3)..pos = const Offset(0.69, 0.60)..scale = 0.8;
    final dock = board.dock(card(2), DockEdge.left, along: 0.10);
    expect(board.screenOf(covered).overlaps(board.dockArea(dock)), isFalse);
    expect(covered.scale, 1.1);
    expect(far.pos, const Offset(0.69, 0.60));
    expect(far.scale, 0.8);
    final after = covered.pos;
    for (var i = 0; i < 2; i++) {
      board.restore(card(2));
      board.minimize(card(2));
    }
    expect(covered.pos, after);
    expect(far.pos, const Offset(0.69, 0.60));
    expect(far.scale, 0.8);
  });

  test('dock words that are not about cards are left alone', () {
    for (final t in ['hide the dock', 'minimize the app', 'what is a dock', 'fold the laundry list file']) {
      expect(board.wants(t), isFalse, reason: t);
    }
    final empty = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    expect(empty.wants('dock it on the left'), isFalse, reason: 'no cards on the table');
  });

  test('skill book knows docking', () {
    for (final t in ['dock it to the left', 'undock them']) {
      expect(HaleySkillBook.match(t)?.id, 'media.picture_board', reason: t);
    }
  });

  test('a dock takes only its titles: the table stays whole, cards under it make room once', () {
    board.arrange(BoardLayout.sideBySide);
    board.dock(card(2), DockEdge.left);
    expect(board.table, const Rect.fromLTRB(0, 0, 1, 1), reason: 'no strip is kept empty (owner, Dec 8)');
    final area = board.dockArea(board.docks.single);
    for (final c in [card(1), card(3)]) {
      expect(board.screenOf(c).overlaps(area), isFalse, reason: 'card ${c.id} clear of the titles');
    }
    expect(board.screenOf(card(1)).right, lessThanOrEqualTo(board.screenOf(card(3)).left + 1e-9),
        reason: 'side by side stays side by side');
  });

  test('a loose card can be moved over a dock and left beside it; only the drop near an edge docks', () {
    board.dock(card(2), DockEdge.left, along: 0.0);
    card(1).pos = const Offset(0.6, 0.6);
    board.move(card(1), const Offset(-0.55, 0));
    expect(card(1).pos.dx, closeTo(0.05, 1e-9), reason: 'nothing stops it over the dock strip');
    expect(board.isDocked(card(1)), isFalse);
    card(1).pos = const Offset(0.1, 0.7);
    board.undock(card(1));
    expect(card(1).pos.dy, closeTo(0.7, 1e-9), reason: 'below the titles: left where it is');
  });

  group('reorder on a dock', () {
    late CardDock d;
    setUp(() {
      d = board.dock(card(1), DockEdge.left);
      board.join(card(2), d);
      board.join(card(3), d);
    });

    test('a card moves to a place on its dock; the first one carries the grip', () {
      var told = 0;
      board.cards.addListener(() => told++);
      expect(board.moveInDock(card(3), 0), isTrue);
      expect(d.ids, [card(3).id, card(1).id, card(2).id]);
      expect(d.head, card(3).id);
      expect(told, 1);
      expect(board.moveInDock(card(3), -4), isFalse, reason: 'already first');
      expect(board.moveInDock(card(3), 99), isTrue);
      expect(d.ids.last, card(3).id);
      board.undock(card(1));
      expect(board.moveInDock(card(1), 0), isFalse, reason: 'not docked');
    });

    test('the slot a dragged card lands in follows the middles it has passed', () {
      // Three titles of 40 at 0, 40, 80; the first is dragged.
      final others = [60.0, 100.0];
      expect(HaleyPictureBoard.dockSlot(others, 20), 0);
      expect(HaleyPictureBoard.dockSlot(others, 61), 1);
      expect(HaleyPictureBoard.dockSlot(others, 99), 1);
      expect(HaleyPictureBoard.dockSlot(others, 140), 2);
    });

    test('the gap opens where the card will land and the rest close up behind it', () {
      const sizes = [40.0, 30.0, 50.0, 40.0];
      expect(HaleyPictureBoard.dockShifts(sizes, 1, 1), [0, 0, 0, 0]);
      expect(HaleyPictureBoard.dockShifts(sizes, 1, null), [0, 0, 0, 0], reason: 'off the dock: no gap');
      expect(HaleyPictureBoard.dockShifts(sizes, 1, 3), [0, 0, -30, -30]);
      expect(HaleyPictureBoard.dockShifts(sizes, 3, 0), [40, 40, 40, 0]);
      expect(HaleyPictureBoard.dockShifts(sizes, 0, 1), [0, -40, 0, 0]);
    });

    test('by voice: top, bottom, up and down the dock', () async {
      expect(board.wants('move the second card to the top of the dock'), isTrue);
      expect(await board.answer('move the second card to the top of the dock'), 'Picture 2 is at the top of the dock.');
      expect(d.ids, [card(2).id, card(1).id, card(3).id]);
      expect(await board.answer('move the second card to the top of the dock'), 'Picture 2 is already at the top of the dock.');
      expect(await board.answer('move the second one to the bottom of the dock'), 'Picture 2 is at the bottom of the dock.');
      expect(d.ids, [card(1).id, card(3).id, card(2).id]);
      expect(await board.answer('move the second card up the dock'), 'Picture 2 is number 2 on the dock.');
      expect(await board.answer('move the first one down in the dock'), 'Picture 1 is number 2 on the dock.');
      expect(d.ids, [card(2).id, card(1).id, card(3).id]);
      board.undock(card(3));
      expect(await board.answer('move the third card to the top of the dock'), 'Picture 3 is not docked.');
    });

    test('skill book knows reordering a dock', () {
      expect(HaleySkillBook.match('move the second card to the top of the dock')?.id, 'media.picture_board');
    });
  });
}
