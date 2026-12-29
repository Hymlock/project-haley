import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/widgets/haley_picture_viewer.dart';

void main() {
  final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4]);

  Future<List<String>> labels(WidgetTester t, {required bool fullScreen}) async {
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () => HaleyPictureActions.menu(c, [png], 0, fullScreen: fullScreen),
          child: const Text('go'),
        ),
      ),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final out = [for (final w in t.widgetList<ListTile>(find.byType(ListTile))) ((w.title as Text).data!)];
    Navigator.of(t.element(find.byType(ListTile).first)).pop();
    await t.pumpAndSettle();
    return out;
  }

  testWidgets('hold menu and full-screen menu are the same menu with the table entries', (t) async {
    HaleyPictureActions.tableItems = (c, b) => [HaleyPictureMenuItem(Icons.flip_to_front, 'Bring to front', () async {})];
    HaleyPictureActions.tableTail = (c, b) => [HaleyPictureMenuItem(Icons.close, 'Take off the table', () async {})];
    addTearDown(() {
      HaleyPictureActions.tableItems = null;
      HaleyPictureActions.tableTail = null;
      HaleyPictureActions.toCardHere = null;
    });
    final held = await labels(t, fullScreen: false);
    expect(held, ['Open full screen', 'Bring to front', 'Save to device', 'Share', 'Details', 'Take off the table']);
    HaleyPictureActions.toCardHere = () async {};
    final full = await labels(t, fullScreen: true);
    expect(full, ['Show as a card', ...held.skip(1)]);
  });
}
