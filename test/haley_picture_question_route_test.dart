import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/haley_photo_search.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('describe this photo uses only the selected image and the existing offline vision bridge', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final board = haleyPictureBoard;
    addTearDown(board.closeAll);
    final selected = Uint8List.fromList([6, 1, 3]);
    final other = Uint8List.fromList([8, 2, 4]);
    final requests = <Object?>[];
    h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
    h.answers['com.local.haley/vision.available'] = (_) => 'ok';
    h.answers['com.local.haley/vision.describe'] = (args) {
      requests.add(args);
      return 'Synthetic selected image description.';
    };
    board.closeAll();
    await h.screen('describe this photo');
    expect(h.spoken, contains('Choose a picture'));
    expect(requests, isEmpty);
    for (final run in [h.screen, h.card]) {
      board.closeAll();
      board.add([(bytes: other, label: 'Other fixture'), (bytes: selected, label: 'Selected fixture')]);
      for (final wording in ['describe this photo', "what's in this picture"]) {
        await run(wording);
        expect(h.spoken, contains('Synthetic selected image description'));
        expect(h.asked, isEmpty);
        expect((requests.last as Map)['image'], selected);
      }
    }
    await h.card('describe this photo', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(requests, hasLength(4));
    h.answers['com.local.haley/vision.available'] = (_) => 'Local vision is unavailable.';
    await h.screen('describe this photo');
    expect(h.spoken, contains('Model selection'));
    expect(h.spoken, contains('Photo and camera understanding'));
    await h.card('describe this photo');
    expect(h.spoken, contains('Photo and camera understanding'));
    expect(h.asked, isEmpty, reason: 'no online or pure chat substitute for the selected image');
    expect(requests, hasLength(4));
  });

  test('what does this say reads an exact selected picture, never an unrelated screen', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final board = haleyPictureBoard;
    board.closeAll();
    addTearDown(board.closeAll);
    const ask = 'what does this say';
    final selected = Uint8List.fromList([5, 3, 7]);
    var ocr = 0;
    h.answers['haley/document.readPictureText'] = (args) {
      ocr++;
      expect((args as Map)['bytes'], selected);
      return {'status': 'OK', 'text': 'Synthetic words on the selected picture.'};
    };
    await h.screen(ask);
    expect(h.spoken, contains('Choose a picture'));
    expect(h.asked, isEmpty);
    expect(ocr, 0);

    board.add([(bytes: Uint8List.fromList([4]), label: 'Other fixture'),
      (bytes: selected, label: 'Selected fixture')]);
    var visionReads = 0;
    h.answers['com.local.haley/vision.available'] = (_) {
      visionReads++;
      return 'Local vision is unavailable.';
    };
    for (final run in [h.screen, h.card]) {
      for (final words in [ask, 'read the text in this photo']) {
        await run(words);
        expect(h.spoken, contains('Synthetic words on the selected picture'));
        expect(h.asked, isEmpty);
      }
    }
    await h.card('read the text in this photo', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(ocr, 4);
    expect(visionReads, 0, reason: 'reading text uses only the selected photo and local OCR');
  });

  test('revoking photo access during OCR suppresses its late words', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final board = haleyPictureBoard;
    board.closeAll();
    addTearDown(board.closeAll);
    final priorShow = HaleyPhotoSearch.showOnTable;
    HaleyPhotoSearch.showOnTable = (pictures) async { board.add(pictures); };
    addTearDown(() => HaleyPhotoSearch.showOnTable = priorShow);
    final image = Uint8List.fromList([2, 7, 8]);
    var allowed = true;
    var reads = 0;
    h.answers['haley/media_library.photos'] = (_) => {
      'status': 'OK', 'items': [
        {'id': 4, 'name': 'Synthetic chosen photo', 'taken': 20, 'photoVersion': 19, 'album': 'Fixture'},
      ],
    };
    h.answers['haley/media_library.photo'] = (_) =>
        {'status': 'OK', 'jpeg': image, 'photoVersion': 19, 'stamp': 'fixture'};
    h.answers['haley/media_library.reviewPhotos'] = (args) {
      expect((args as Map)['versions'], {'4': 19});
      return allowed ? {'status': 'OK', 'verified': true} : {'status': 'NEEDS_PERMISSION'};
    };
    h.answers['haley/document.readPictureText'] = (_) {
      reads++;
      allowed = false;
      return {'status': 'OK', 'text': 'Private fixture that must not be shown.'};
    };
    await h.screen('show my phone photos');
    expect(board.front?.label, 'Synthetic chosen photo', reason: h.spoken);
    await h.screen('what does this say');
    expect(reads, 1);
    expect(h.spoken, contains('current access'));
    expect(h.spoken, isNot(contains('Private fixture')));
    expect(h.asked, isEmpty);
    await h.screen('what does this say');
    expect(h.spoken, contains('current access'));
    expect(reads, 1);
  });

  test('app and wake cannot describe a selected phone photo after its grant changes', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final board = haleyPictureBoard;
    final priorShow = HaleyPhotoSearch.showOnTable;
    HaleyPhotoSearch.showOnTable = (pictures) async { board.add(pictures); };
    addTearDown(() {
      board.closeAll();
      HaleyPhotoSearch.showOnTable = priorShow;
    });
    final image = Uint8List.fromList([9, 7, 5]);
    final other = Uint8List.fromList([2, 4, 6]);
    var allowed = true;
    var reads = 0;
    h.answers['haley/media_library.photos'] = (_) => {
      'status': 'OK', 'items': [
        {'id': 6, 'name': 'Photo A', 'taken': 20, 'photoVersion': 21, 'album': 'Fixture'},
        {'id': 5, 'name': 'Photo B', 'taken': 10, 'photoVersion': 20, 'album': 'Fixture'},
      ],
    };
    h.answers['haley/media_library.photo'] = (args) =>
        (args as Map)['id'] == 6
          ? {'status': 'OK', 'jpeg': image, 'photoVersion': 21, 'stamp': 'A'}
          : {'status': 'OK', 'jpeg': other, 'photoVersion': 20, 'stamp': 'B'};
    h.answers['haley/media_library.reviewPhotos'] = (args) {
      final versions = (args as Map)['versions'] as Map;
      expect(versions, isNotEmpty);
      expect(versions.entries.every((item) => {'6': 21, '5': 20}[item.key] == item.value), isTrue);
      // The overall selected-library grant is still on. Only A was removed.
      return allowed || !versions.containsKey('6')
          ? {'status': 'OK', 'verified': true}
          : {'status': 'GONE'};
    };
    h.answers['haley/memory.info'] = (_) => {'available': 8 << 30, 'low': false};
    h.answers['com.local.haley/vision.available'] = (_) => 'ok';
    h.answers['com.local.haley/vision.describe'] = (args) {
      if ((args as Map)['image'].toString() == other.toString()) return 'Photo B is still readable.';
      reads++;
      allowed = false;
      return 'Private stale description from the earlier grant.';
    };
    for (final run in [h.screen, h.card]) {
      allowed = true;
      board.closeAll();
      await h.screen('show my phone photos');
      expect(board.cards.value, hasLength(2));
      board.bringToFront(board.cards.value.singleWhere((item) => item.label == 'Photo A'));
      final before = reads;
      await run('describe this photo');
      expect(h.spoken, isNot(contains('Private stale description')));
      expect(h.spoken, contains('current access'));
      expect(reads, before + 1);
      await run('describe this photo');
      expect(h.spoken, contains('current access'));
      expect(reads, before + 1);
      board.bringToFront(board.cards.value.singleWhere((item) => item.label == 'Photo B'));
      await run('describe this photo');
      expect(h.spoken, contains('Photo B is still readable'));
      expect(reads, before + 1);
    }
  });

  test('the same card with edited bytes cannot receive a description for its old pixels', () async {
    final entered = Completer<void>();
    final done = Completer<String>();
    final board = HaleyPictureBoard(recent: (_) async => [], keep: (_, _) async => false,
      makeAnother: (_) async => '', describe: (bytes, text) {
        entered.complete();
        return done.future;
      });
    final card = board.show(Uint8List.fromList([1, 2, 3]), 'Before');
    final answer = board.lookAt(card, 'describe this photo');
    await entered.future;
    card.bytes = Uint8List.fromList([3, 2, 1]);
    done.complete('Stale fixture description');
    expect(await answer, isNot(contains('Stale fixture description')));
  });
}
