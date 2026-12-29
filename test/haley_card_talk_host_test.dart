// The wake panel asks once with every open card; its own cards are told what to do (owner, Dec 11).
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/widgets/haley_card_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1]);

  Future<Map<Object?, Object?>?> talk(String words, {bool full = false}) async {
    final layer = [for (final c in haleyPictureBoard.inOrder) 'l:${c.id}'];
    return await HaleyCardHost.handle(MethodCall('talk', {
      'words': words,
      'cards': [
        {'key': 'p:1', 'kind': 'sound', 'docked': false, 'folded': false},
        {'key': 'p:2', 'kind': 'document', 'docked': true, 'folded': true},
      ],
      'order': ['p:1', ...layer, 'p:2'],
      'top': 'p:2',
      'full': full,
    })) as Map<Object?, Object?>?;
  }

  setUp(() {
    haleyPictureBoard.closeAll();
    haleyPictureBoard.add([(bytes: png, label: 'A cat'), (bytes: png, label: 'A boat')]);
  });

  test('words about a code in the picture are left to the code reader', () async {
    const said = 'read the QR code in this picture';
    expect(await talk(said), isNull);
    for (final ask in ['words', 'wants']) {
      expect(await HaleyCardHost.handle(MethodCall(ask, {'words': said})), ask == 'wants' ? isFalse : isNull);
    }
    expect(haleyPictureBoard.cards.value.length, 2);
  });

  test('pictures and the panel\'s cards in one request', () async {
    final r = await talk('close sound one and picture two');
    expect(r!['say'], 'Closed sound 1 and picture 2.');
    expect(r['panel'], [
      {'key': 'p:1', 'act': 'close', 'edge': null},
    ]);
    expect(haleyPictureBoard.cards.value.length, 1);
  });

  test('numbers go by the order the cards were opened', () async {
    final r = await talk('dock the first two on the right');
    expect(r!['say'], 'Docked sound 1 and picture 1 on the right.');
    expect(haleyPictureBoard.dockOf(haleyPictureBoard.inOrder.first)?.edge, DockEdge.right);
  });

  test('a question, its answer, and what is already so', () async {
    expect((await talk('close a picture'))!['say'], startsWith('Which one?'));
    expect((await talk('the second one'))!['say'], 'Closed picture 2.');
    expect((await talk('undock the sound'))!['say'], 'Sound 1 is not docked.');
    expect((await talk('undock it'))!['panel'], [
      {'key': 'p:2', 'act': 'undock', 'edge': null},
    ]);
  });

  test('a native full-screen view closes, and other requests are left alone', () async {
    expect((await talk('exit full screen', full: true))!['panel'], [
      {'act': 'closeFull'},
    ]);
    expect(await talk('close picture one and text Mom'), isNull);
    expect(await talk('what time is it'), isNull);
    expect(haleyPictureBoard.cards.value.length, 2);
  });
}
