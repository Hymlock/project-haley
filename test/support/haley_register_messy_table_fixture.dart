import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_pictures.dart';

import 'haley_both_ways.dart';

const sampleMessyTable = 'messy table';
const picturePanelFixture = [
  {'key': 'fixture-panel-sound', 'kind': 'sound'},
];

final class RegisterMessyTable {
  final writes = <bool>[];
  late bool _autoDock;
  void Function(bool)? _save;
  late List<Object> _cards;

  void seed() {
    final board = haleyPictureBoard;
    _autoDock = board.autoDock;
    _save = board.saveAutoDock;
    writes.clear();
    board.autoDock = true;
    board.saveAutoDock = writes.add;
    board.closeAll();
    board.show(
      Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1]),
      'Test sailboat',
    );
    board.show(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 2]), 'Test tree');
    _cards = List<Object>.of(board.cards.value);
  }

  String verify(HaleyBothWays h, {required bool wake}) {
    final board = haleyPictureBoard;
    try {
      expect(
        h.spoken,
        contains('Messy table is on.'),
        reason: wake ? 'wake' : 'screen',
      );
      expect(board.autoDock, false);
      expect(writes, [false], reason: 'one switch change');
      expect(
        board.cards.value,
        _cards,
        reason: 'the request must not rearrange pictures',
      );
      if (wake) expect(h.result['panel'], isEmpty);
      return 'picture_board';
    } finally {
      board.closeAll();
      board.saveAutoDock = _save;
      board.autoDock = _autoDock;
    }
  }
}
