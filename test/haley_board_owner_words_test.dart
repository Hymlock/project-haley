// Owner's phone, Dec 10: picture-table requests that were not understood.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';

void main() {
  Uint8List pic(int n) => Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, n]);
  late HaleyPictureBoard board;
  setUp(() {
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    board.add([(bytes: pic(1), label: 'A cat'), (bytes: pic(2), label: 'A boat')]);
  });

  test('everyday words reach the picture table', () {
    for (final said in [
      'My last picture',
      'Open my last four pictures',
      'Pictures right',
      'Doc pictures to the right',
      'All my pictures on the right',
      'Organize these by grid',
      'Close my gallery',
    ]) {
      expect(board.wants(said), isTrue, reason: said);
    }
    expect(board.wants('the latest picture you made is too dark'), isFalse);
  });

  test('docking without a verb docks them all on that side', () async {
    for (final said in ['Pictures right', 'Doc pictures to the right', 'All my pictures on the right']) {
      board.allCards(AllCards.undock);
      await board.answer(said);
      expect(board.inOrder.every((c) => board.dockOf(c)?.edge == DockEdge.right), isTrue, reason: said);
    }
  });

  test('close my gallery closes the pictures', () async {
    await board.answer('Close my gallery');
    expect(board.showing, isFalse);
  });

  group('several cards at once', () {
    late List<int> ids;
    setUp(() {
      board.add([for (var n = 3; n <= 5; n++) (bytes: pic(n), label: 'Picture $n')]);
      ids = [for (final c in board.inOrder) c.id];
    });
    Future<List<int>> left(String said) async {
      expect(board.wants(said), isTrue, reason: said);
      await board.answer(said);
      return [for (final c in board.inOrder) ids.indexOf(c.id) + 1];
    }

    for (final (said, want) in [
      ('Close pictures one and two', [3, 4, 5]),
      ('Close the first and second', [3, 4, 5]),
      ('close the first, third and fifth pictures', [2, 4]),
      ('hide cards 2 through 4', [1, 5]),
      ('get rid of the last two', [1, 2, 3]),
      ('close everything but the second one', [2]),
      ('close all the pictures except one and three', [1, 3]),
      ('close picture 2 and picture 4', [1, 3, 5]),
      ('close the second one', [1, 3, 4, 5]),
    ]) {
      test(said, () async => expect(await left(said), want));
    }

    test('what she says back', () async {
      expect(await board.answer('Close pictures one and two'), 'Closed pictures 1 and 2.');
      expect(await board.answer('dock the first and third on the right'), 'Docked pictures 1 and 3 on the right.');
      expect(board.inOrder.map((c) => board.isDocked(c)), [true, false, true]);
    });

    test('"which one" is finished by the next words', () async {
      for (final (ask, reply, want) in [
        ('close a card', 'the first and second', 'Closed pictures 1 and 2.'),
        ('make a picture bigger', 'two', 'Bigger: picture 2.'),
        ('dock one on the left', 'the last one', contains('on the left')),
      ]) {
        expect(await board.answer(ask), startsWith('Which one?'), reason: ask);
        expect(board.wants(reply), isTrue, reason: reply);
        expect(await board.answer(reply), want, reason: ask);
      }
      expect(board.wants('two'), isFalse, reason: 'nothing is waiting any more');
    });

    test('other numbers are left alone', () {
      for (final said in ['set an alarm for two and three', 'remind me at one to call Mom', 'what is two and two', 'send a text to both of them', 'move my meeting from two to three']) {
        expect(board.wants(said), isFalse, reason: said);
      }
    });
  });
}
