import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/widgets/haley_card_host.dart';

// The All cards commands (owner, Dec 8 06:46/06:47 EST): close all, dock all (to an edge, left
// by default), undock all, organize (grid, side by side, stack, by type, by time), the same
// from every card's hold menu, the wake panel's own menu (haley/card_host) and by voice.
void main() {
  Uint8List pic(int n) => Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, n]);
  late HaleyPictureBoard board;

  setUp(() {
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    board.add([(bytes: pic(1), label: 'A cat'), (bytes: pic(2), label: 'A boat'), (bytes: pic(3), label: 'a cat')]);
  });

  List<String> labels(List<PictureCard> list) => [for (final c in list) '${c.id}:${c.label}'];

  group('organize', () {
    test('by time puts the newest first; spoken numbers stay', () {
      expect(board.allCards(AllCards.organize, layout: BoardLayout.byTime), 'Newest first.');
      expect(labels(board.laidOut(BoardLayout.byTime)), ['3:a cat', '2:A boat', '1:A cat']);
      expect(board.inOrder.first.id, 1, reason: 'picture 1 is still picture 1');
      final newest = board.inOrder[2], oldest = board.inOrder[0];
      expect(newest.pos.dy, lessThan(oldest.pos.dy), reason: 'newest at the top');
      expect(newest.pos, const Offset(0.03, 0.08));
    });

    test('by type puts the same kind together', () {
      expect(board.allCards(AllCards.organize, layout: BoardLayout.byType), 'Organized by type.');
      expect(labels(board.laidOut(BoardLayout.byType)), ['1:A cat', '3:a cat', '2:A boat']);
      expect(board.inOrder[2].pos, const Offset(0.53, 0.08), reason: 'the second cat beside the first');
    });

    test('grid, side by side and stack, and organizing undocks first', () {
      board.dockAll(DockEdge.left);
      expect(board.allCards(AllCards.organize), 'In a grid.');
      expect(board.docks, isEmpty);
      expect(board.allCards(AllCards.organize, layout: BoardLayout.sideBySide), 'Side by side.');
      expect(board.allCards(AllCards.organize, layout: BoardLayout.stack), 'Stacked.');
      final step = board.inOrder[1].pos - board.inOrder[0].pos;
    expect(step.dx, closeTo(0.03, 1e-9));
    expect(step.dy, closeTo(0.04, 1e-9));
    });
  });

  group('close, dock, undock', () {
    test('dock all goes left unless an edge is given; undock all; close all', () {
      expect(board.allCards(AllCards.dock), 'Docked them on the left.');
      expect(board.docks.single.edge, DockEdge.left);
      expect(board.docks.single.ids.length, 3);
      expect(board.allCards(AllCards.dock, edge: DockEdge.right), 'Docked them on the right.');
      expect(board.docks.single.edge, DockEdge.right);
      expect(board.allCards(AllCards.undock), 'Undocked them.');
      expect(board.allCards(AllCards.undock), 'None of them is docked.');
      expect(board.allCards(AllCards.close), 'Closed them.');
      expect(board.showing, isFalse);
      expect(board.allCards(AllCards.organize), 'There are no cards open.');
    });
  });

  group('voice', () {
    final said = {
      'close all cards': 'Closed them.',
      'dock all the cards': 'Docked them on the left.',
      'dock all the cards on the right': 'Docked them on the right.',
      'organize the cards by type': 'Organized by type.',
      'organise the cards by time': 'Newest first.',
      'sort them newest first': 'Newest first.',
      'arrange the cards side by side': 'Side by side.',
      'cascade the cards': 'Stacked.',
      'organize the cards': 'In a grid.',
      'put them in a grid': 'Spread out.',
    };
    for (final MapEntry(key: words, value: reply) in said.entries) {
      test('"$words"', () async {
        expect(board.wants(words), isTrue);
        expect(await board.answer(words), reply);
      });
    }

    test('"undock all the cards" after docking', () async {
      await board.answer('dock all the cards at the top');
      expect(board.docks.single.edge, DockEdge.top);
      expect(await board.answer('undock all the cards'), 'Undocked them.');
      expect(board.docks, isEmpty);
    });

    test('"organize the cards by time" lays them out newest first', () async {
      await board.answer('organize the cards by time');
      expect(board.inOrder[2].pos, const Offset(0.03, 0.08));
    });

    test('files are not cards', () {
      expect(board.wants('organize my files by type'), isFalse);
      expect(HaleySkillBook.match('sort my haley folder by type')?.id, 'doc.batch_files');
    });

    test('skill book', () {
      for (final words in ['close all cards', 'dock all the cards', 'undock all the cards', 'organize the cards by type', 'organize the cards by time', 'put them in a grid', 'cascade the cards']) {
        expect(HaleySkillBook.match(words)?.id, 'media.all_cards', reason: words);
      }
    });
  });

  test('every command, by menu or voice, is passed on for the panel, even with no cards here', () async {
    final heard = <String>[];
    board.onAllCards = (act, edge, layout) => heard.add('${act.name} ${edge.name} ${layout.name}');
    await board.answer('dock all the cards on the right');
    await board.answer('organize the cards by type');
    await board.answer('spread them out');
    await board.answer('close all cards');
    expect(board.allCards(AllCards.organize, layout: BoardLayout.byTime), 'There are no cards open.');
    expect(heard, ['dock right grid', 'organize left byType', 'organize left grid', 'close left grid', 'organize left byTime']);
  });

  group('the wake panel asks through haley/card_host', () {
    tearDown(haleyPictureBoard.closeAll);

    testWidgets('tellPanel sends {act, edge, layout} on haley/card_host', (tester) async {
      final sent = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(HaleyCardHost.channel, (call) async {
        sent.add([call.method, call.arguments]);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(HaleyCardHost.channel, null));
      HaleyCardHost.tellPanel(AllCards.dock, DockEdge.bottom, BoardLayout.grid);
      await tester.pump();
      expect(sent, [
        ['allCards', {'act': 'dock', 'edge': 'bottom', 'layout': 'grid'}],
      ]);
    });

    test('docked counts the docks, for the panel menu', () async {
      haleyPictureBoard.show(pic(5), 'Five');
      expect(await HaleyCardHost.handle(const MethodCall('docked')), 0);
      haleyPictureBoard.dockAll(DockEdge.left);
      expect(await HaleyCardHost.handle(const MethodCall('docked')), 1);
    });

    test('allCards acts on the shared board and answers', () async {
      haleyPictureBoard.show(pic(7), 'One');
      haleyPictureBoard.show(pic(8), 'Two');
      expect(await HaleyCardHost.handle(const MethodCall('allCards', {'act': 'dock', 'edge': 'top'})), 'Docked them at the top.');
      expect(haleyPictureBoard.docks.single.edge, DockEdge.top);
      expect(await HaleyCardHost.handle(const MethodCall('allCards', {'act': 'organize', 'layout': 'byTime'})), 'Newest first.');
      expect(haleyPictureBoard.docks, isEmpty);
      expect(await HaleyCardHost.handle(const MethodCall('allCards', {'act': 'explode'})), isNull);
      expect(await HaleyCardHost.handle(const MethodCall('allCards', {'act': 'close'})), 'Closed them.');
      expect(haleyPictureBoard.showing, isFalse);
    });
  });
}
