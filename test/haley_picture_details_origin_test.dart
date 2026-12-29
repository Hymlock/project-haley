import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_picture_viewer.dart';

// A 1x1 PNG.
final _png = Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0, 0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]);

void main() {
  for (final made in [true, false]) {
    testWidgets('Details says "made by Haley" only for a picture Haley made ($made)', (t) async {
      late BuildContext ctx;
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) { ctx = c; return const SizedBox(); })));
      await t.runAsync(() async {
        HaleyPictureActions.details(ctx, _png, made: made);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await t.pumpAndSettle();
      expect(find.text('Picture details'), findsOneWidget);
      expect(find.textContaining('1 × 1 pixels'), findsOneWidget);
      expect(find.textContaining('Made on this phone by Haley'), made ? findsOneWidget : findsNothing);
    });
  }

  for (final made in [true, false]) {
    testWidgets('menu, Open full screen, then Details keeps the origin ($made)', (t) async {
      late BuildContext ctx;
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) { ctx = c; return const SizedBox(); })));
      unawaited(HaleyPictureActions.menu(ctx, [_png], 0, made: made));
      await t.pumpAndSettle();
      await t.tap(find.text('Open full screen'));
      for (var i = 0; i < 10; i++) { await t.pump(const Duration(milliseconds: 100)); }
      expect(find.byType(HaleyPictureViewer), findsOneWidget);
      expect(t.widget<HaleyPictureViewer>(find.byType(HaleyPictureViewer)).made, made);
    });
  }

  test('nothing claims Haley made a picture unless told so', () {
    expect(const HaleyPictureViewer(images: []).made, isFalse);
    expect(HaleyPicture(images: [_png]).made, isFalse);
  });
}
