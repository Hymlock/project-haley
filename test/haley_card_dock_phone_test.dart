import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/widgets/haley_picture_board_overlay.dart';

// The phone bug of Dec 8 (RedMagic, over the calculator, build 41bc96d): "dock the second one
// on the left" drew the folded title over picture 1's title (two labels read as one garbled
// line, "2 aaiblue..."), the dock sat on top of picture 1 instead of beside the loose cards,
// and a thin line stayed at the right edge. Drawn at the phone's size (1080 x 2400 at 3x).
void main() {
  /// A real square picture (the layer decodes it, as on the phone), one colour per card.
  Future<Uint8List> picture(WidgetTester tester, int n) async => (await tester.runAsync(() async {
        final rec = ui.PictureRecorder();
        Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..color = Color.fromARGB(255, 40 * n % 256, 90, 200));
        final img = await rec.endRecording().toImage(64, 64);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        return data!.buffer.asUint8List();
      }))!;

  final layer = GlobalKey();

  /// Lets pictures decode (real work, off the fake clock), then lets the frame settle.
  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pumpAndSettle();
  }

  Future<HaleyPictureBoard> phone(WidgetTester tester, int n) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    board.add([for (var i = 1; i <= n; i++) (bytes: await picture(tester, i), label: 'a blue picture $i')]);
    // The wake panel's card layer: dark theme, see-through, over another app.
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(useMaterial3: true),
      color: Colors.transparent,
      home: RepaintBoundary(
        key: layer,
        child: Material(type: MaterialType.transparency, child: HaleyPictureBoardOverlay(board: board, attach: false)),
      ),
    ));
    await settle(tester);
    return board;
  }

  Rect face(WidgetTester tester, PictureCard c) => tester.getRect(find.byKey(ValueKey('card-face-${c.id}')));

  Rect dockRect(WidgetTester tester, CardDock d) => tester.getRect(find.byKey(ValueKey('dock-${d.head}')));

  /// Every title's words lie on its own card only: no other card's text is under them.
  void oneLabelPerTitle(WidgetTester tester, HaleyPictureBoard board) {
    for (final c in board.cards.value) {
      final mine = face(tester, c);
      final title = find.descendant(of: find.byKey(ValueKey('card-face-${c.id}')), matching: find.text(c.label));
      expect(title, findsOneWidget, reason: 'card ${c.id} has one label');
      final words = tester.getRect(title);
      for (final o in board.cards.value) {
        if (o == c) continue;
        for (final t in tester.widgetList<Text>(find.descendant(of: find.byKey(ValueKey('card-face-${o.id}')), matching: find.byType(Text)))) {
          final r = tester.getRect(find.byWidget(t));
          expect(r.overlaps(words), isFalse, reason: 'card ${o.id} text "${t.data}" lies under card ${c.id}\'s title');
        }
      }
      // The face hides what is under it.
      final box = tester.widget<Container>(find.byKey(ValueKey('card-face-${c.id}')));
      expect((box.decoration! as BoxDecoration).color!.a, greaterThanOrEqualTo(0.9));
      expect(mine.isEmpty, isFalse);
    }
  }

  void docksBesideLooseCards(WidgetTester tester, HaleyPictureBoard board) {
    for (final d in board.docks) {
      final r = dockRect(tester, d);
      for (final c in board.cards.value.where((c) => !board.isDocked(c))) {
        final f = face(tester, c);
        expect(r.overlaps(f), isFalse, reason: 'dock ${d.edge} $r covers card ${c.id} $f');
      }
    }
  }

  /// The layer's own pixels along the screen's edges: nothing but cards and docks (and their
  /// shadows) may be drawn there.
  Future<void> noEdgeLine(WidgetTester tester, HaleyPictureBoard board) async {
    final boundary = layer.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = (await tester.runAsync(() => boundary.toImage(pixelRatio: 1)))!;
    final data = (await tester.runAsync(() => img.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
    final allowed = [
      for (final c in board.cards.value.where((c) => !board.isDocked(c))) face(tester, c).inflate(30),
      for (final d in board.docks) dockRect(tester, d).inflate(30),
    ];
    final w = img.width, h = img.height;
    final stray = <String>[];
    void look(int x, int y) {
      final a = data.getUint8((y * w + x) * 4 + 3);
      if (a == 0) return;
      final p = Offset(x + 0.5, y + 0.5);
      if (allowed.any((r) => r.contains(p))) return;
      if (stray.length < 5) stray.add('($x,$y) alpha $a');
    }

    for (var y = 0; y < h; y++) {
      for (final x in [0, 1, 2, w - 3, w - 2, w - 1]) {
        look(x, y);
      }
    }
    for (var x = 0; x < w; x++) {
      for (final y in [0, 1, 2, h - 3, h - 2, h - 1]) {
        look(x, y);
      }
    }
    img.dispose();
    expect(stray, isEmpty, reason: 'drawn along an edge with no card there');
  }

  for (final n in [2, 3, 4]) {
    testWidgets('$n pictures, "dock the second one on the left": one label per title, the dock beside the cards, no edge line', (tester) async {
      final board = await phone(tester, n);
      expect(await board.answer('dock the second one on the left'), 'Docked picture 2 on the left.');
      await settle(tester);
      oneLabelPerTitle(tester, board);
      docksBesideLooseCards(tester, board);
      await noEdgeLine(tester, board);

      // Picture 1 moved aside, still whole on screen.
      final one = face(tester, board.inOrder.first);
      expect(one.left, greaterThanOrEqualTo(dockRect(tester, board.docks.single).right));
      expect(one.right, lessThanOrEqualTo(360.5));
    });
  }

  testWidgets('docks on every edge, new pictures and pulled-out cards keep clear of the docks', (tester) async {
    final board = await phone(tester, 4);
    for (final words in ['dock the first one on the right', 'dock the third one at the top', 'dock the fourth one at the bottom', 'unfold the third one']) {
      await board.answer(words);
      await settle(tester);
      docksBesideLooseCards(tester, board);
      oneLabelPerTitle(tester, board);
    }
    board.add([(bytes: await picture(tester, 9), label: 'a new one')]);
    board.duplicate(board.inOrder[1]);
    await settle(tester);
    docksBesideLooseCards(tester, board);
    board.undock(board.inOrder.first, at: const Offset(0.7, 0.4));
    await settle(tester);
    docksBesideLooseCards(tester, board);
    await noEdgeLine(tester, board);
  });

  testWidgets('undocking and closing leave nothing behind on the edges', (tester) async {
    final board = await phone(tester, 3);
    await board.answer('dock the second one on the left');
    await settle(tester);
    await board.answer('undock them');
    await settle(tester);
    await noEdgeLine(tester, board);
    await board.answer('close all the cards');
    await settle(tester);
    await noEdgeLine(tester, board);
  });
}
