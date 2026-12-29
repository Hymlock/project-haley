import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_card_order.dart';
import 'package:private_agent/services/haley_picture_board.dart';

// The layer's half of the shared card order: every show, raise and close
// reaches the panel, and a reattached surface gets the order again.
void main() {
  Uint8List px(int n) => Uint8List.fromList([n, n, n]);

  test('show, raise, close and reattach each send the order back to front', () {
    final board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    final sent = <List<int>>[];
    final order = HaleyCardOrder(board, sent.add);

    final a = board.show(px(1), 'A');
    final b = board.show(px(2), 'B');
    expect(sent.last, [a.id, b.id]);

    board.bringToFront(a);
    expect(sent.last, [b.id, a.id]);

    final before = sent.length;
    board.bringToFront(a); // already in front: nothing new to tell
    expect(sent.length, before);

    order.replay();
    expect(sent.length, before + 1);
    expect(sent.last, [b.id, a.id]);

    board.close(a);
    expect(sent.last, [b.id]);
    board.closeAll();
    expect(sent.last, isEmpty);

    order.dispose();
    board.show(px(3), 'C');
    expect(sent.last, isEmpty);
  });
}
