import 'package:flutter/foundation.dart';

import 'haley_picture_board.dart';

/// Sends the board's cards back to front (PictureCard ids) whenever that changes: a card
/// shown, raised or closed. The wake panel keeps one card order for its own cards and these
/// (HaleyCardFocus.java), so "this card" is the one in front on either side.
class HaleyCardOrder {
  HaleyCardOrder(this.board, this.send) {
    board.cards.addListener(_changed);
  }

  final HaleyPictureBoard board;
  final void Function(List<int> ids) send;
  List<int>? _sent;

  void _changed() {
    final ids = [for (final c in board.cards.value) c.id];
    if (_sent != null && listEquals(ids, _sent)) return;
    _sent = ids;
    send(ids);
  }

  /// A surface reattached: send the order again even if it did not change.
  void replay() {
    _sent = null;
    _changed();
  }

  void dispose() => board.cards.removeListener(_changed);
}
