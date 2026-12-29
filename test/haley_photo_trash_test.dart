// Deleting the phone's own photos and videos by voice: the cards on the table or a named one, a
// yes bound to exactly those, Android's trash, and never a picture edit (owner, Dec 11).
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_photo_trash.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_picture_edits.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const library = MethodChannel('haley/media_library');
  late HaleyPictureBoard board;
  late HaleyPhotoTrash trash;
  late List<List<String>> sent;
  late List<List<String>> names;
  late Map<String, Object> reply;
  late DateTime now;
  late Set<int> missingStamp;
  String stamp(int id) => "IMG_$id.jpg|1|2|3|4|5";
  String uri(int id) => 'content://media/external/images/media/$id';

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    missingStamp = {};
    sent = [];
    names = [];
    reply = {};
    now = DateTime(2026, 12, 11, 18);
    messenger.setMockMethodCallHandler(library, (call) async {
      final a = call.arguments as Map;
      switch (call.method) {
        case 'photos':
          return {
            'status': 'OK',
            'items': [for (var id = 60; id > 60 - (a['limit'] as int); id--) {'id': id, 'name': 'IMG_$id.jpg', 'album': 'Camera', 'taken': id, 'photoVersion': id}],
          };
        case 'photo':
          return {'status': 'OK', 'jpeg': Uint8List.fromList([a['id'] as int]), 'photoVersion': a['id'],
            if (!missingStamp.contains(a['id'])) 'stamp': stamp(a['id'] as int)};
        case 'reviewPhotos':
          return {'status': 'OK', 'verified': true};
        case 'search':
          return {
            'status': 'OK',
            'items': [
              {'uri': 'content://media/external/video/media/7', 'title': 'Beach day', 'file': 'beach.mp4', 'stamp': 'beach.mp4|1|2|3|4|5'},
              {'uri': 'content://media/external/video/media/8', 'title': 'Beach day two', 'file': 'b2.mp4'},
            ],
          };
        case 'trash':
          final uris = (a['uris'] as List).cast<String>();
          sent.add(uris);
          names.add((a['names'] as List).cast<String>());
          return reply.isEmpty ? {'status': 'OK', 'gone': uris} : reply;
      }
      return null;
    });
    board = HaleyPictureBoard(recent: (_) async => const [], keep: (_, _) async => true);
    HaleyPhotoSearch.clearTable = board.closeAll;
    trash = HaleyPhotoTrash(search: HaleyPhotoSearch(show: (p) async => board.add(p)), clock: () => now)..board = board;
    board.deletesPhotos = trash.wants;
  });
  tearDown(() => HaleyPhotoSearch.clearTable = null);

  Future<String> say(String words) async {
    expect(trash.wants(words), isTrue, reason: words);
    return (await trash.answer(words))!.spoken;
  }

  Future<void> open(int n) => HaleyPhotoSearch(show: (p) async => board.add(p)).answer('show my last $n photos');

  test('the photos on the screen, after a yes, and their cards go with them', () async {
    for (final words in ['Delete these four photos', 'delete these photos', 'please delete all of them', 'move these photos to the trash', 'get rid of all the photos']) {
      board.closeAll();
      sent.clear();
      await open(4);
      expect(await say(words), contains('Move these 4 photos'), reason: words);
      expect(sent, isEmpty);
      expect(await say('yes'), startsWith('Done.'));
      expect(sent.single, [uri(60), uri(59), uri(58), uri(57)]);
      expect(board.cards.value, isEmpty);
    }
  });

  test('Android says what happened, and each answer is said as it is', () async {
    for (final (status, words) in [
      ('LEFT', 'could not look into its trash'), ('CHANGED', 'nothing was deleted'), ('BUSY', 'still asking'), ('UNSURE', 'could not check'),
    ]) {
      board.closeAll();
      await open(1);
      reply = {'status': status, 'gone': status == 'LEFT' ? [uri(60)] : const <String>[]};
      await say('delete this photo');
      expect(await say('yes'), contains(words), reason: status);
      expect(board.cards.value.length, status == 'LEFT' ? 0 : 1, reason: status);
    }
    expect(names.last, [stamp(60)], reason: 'the file she showed goes with its id');
  });

  test('a yes from a conversation that ended deletes nothing', () async {
    await open(1);
    await say('delete this photo');
    HaleyDocumentTools.endSession();
    expect((await trash.answer('yes'))?.spoken ?? '', isNot(startsWith('Done')));
    expect(sent, isEmpty);
  });

  test('some of them, by number', () async {
    for (final (words, ids) in [
      ('delete photo two', [59]),
      ('delete the first and third photos', [60, 58]),
      ('delete photos one and four', [60, 57]),
      ('delete the last two photos', [58, 57]),
      ('delete everything except the second one', [60, 58, 57]),
    ]) {
      board.closeAll();
      sent.clear();
      await open(4);
      await say(words);
      await say('yes');
      expect(sent.single.toSet(), {for (final i in ids) uri(i)}, reason: words);
      expect(board.cards.value.length, 4 - ids.length, reason: words);
    }
  });

  test('no, other words, and a minute gone all leave everything alone', () async {
    await open(4);
    await say('delete these photos');
    expect(await say('no'), 'Okay. Nothing was deleted.');
    expect(trash.wants('yes'), isFalse);
    await say('delete these photos');
    expect(trash.wants('what time is it'), isFalse);
    expect(trash.wants('yes'), isFalse);
    await say('delete these photos');
    now = now.add(const Duration(seconds: 61));
    expect(trash.wants('yes'), isFalse);
    await say('delete these photos');
    reply = {'status': 'DECLINED'};
    expect(await say('yes'), 'Okay. Nothing was deleted.');
    expect(board.cards.value.length, 4);
  });

  test('the yes is for the photos she named, whatever is opened since', () async {
    await open(1);
    await say('delete this photo');
    await open(3);
    await say('yes');
    expect(sent.single, [uri(60)]);
  });

  test('an unverified photo batch never opens either confirmation route', () async {
    for (final wake in [false, true]) {
      trash.fromPanel = wake;
      board.closeAll();
      missingStamp = {59};
      await open(2);
      expect(board.inOrder.length, 2, reason: 'the photos are still viewable');
      expect(await say('delete these photos'), contains('could not verify'));
      expect(trash.waiting, isFalse);
      expect(trash.wants('yes'), isFalse);
      expect((await trash.answer('yes'))?.result, isNull);
      expect(sent, isEmpty);
    }
  });

  test('a named video with no versioned receipt stays in the library', () async {
    expect(await say('delete the video called beach day two'), contains('could not verify'));
    expect(trash.waiting, isFalse);
    expect(sent, isEmpty);
  });

  test('photos that are not open are shown first', () async {
    expect(await say('delete my last two photos'), contains('Move these 2 photos'));
    expect(board.cards.value.length, 2);
    board.closeAll();
    expect(await say('delete all my photos'), startsWith('I only delete photos you can see'));
    board.closeAll();
    expect(await say('delete these photos'), startsWith('None of your phone photos is open'));
    expect(sent, isEmpty);
  });

  test('a picture Haley made and an edited copy are not phone photos', () async {
    await open(2);
    board.add([(bytes: Uint8List.fromList([1, 2]), label: 'A fox')]);
    expect(await say('delete all the pictures'), contains('I left out one'));
    expect(await say('no'), isNotEmpty);
    expect(await say('delete picture three'), contains("isn't a photo on your phone"));
    board.closeAll();
    board.add([(bytes: Uint8List.fromList([1, 2]), label: 'A fox')]);
    expect(trash.wants('delete this picture'), isFalse);
    expect(board.wants('delete this picture'), isTrue);
  });

  test('a video by its name', () async {
    expect(await say('delete the video called beach day'), contains('the video Beach day'));
    await say('yes');
    expect(sent.single, ['content://media/external/video/media/7']);
    expect(await say('delete the clip named beach'), startsWith('I found 2 that match'));
    expect(await say('delete the video called wedding'), startsWith('I found no video'));
  });

  test('from the wake card the panel asks Android; a queued step never deletes', () async {
    trash.fromPanel = true;
    await open(1);
    await say('delete this photo');
    final r = await trash.answer('yes');
    expect(r!.result, {'launch': 'media-trash', 'uris': [uri(60)], 'names': [stamp(60)]});
    expect(sent, isEmpty);
    final queued = await runZoned(() => trash.answer('delete this photo'), zoneValues: {HaleyDocumentTools.turnKey: Object()});
    expect(queued!.spoken, contains('on its own'));
    expect(trash.waiting, isFalse);
  });

  test('deleting a picture is never an edit, and deleting something in it still is', () {
    for (final t in ['Delete these four photos', 'delete it', 'remove this picture', 'get rid of the last two photos', 'erase picture two',
        'please delete all of my photos from my phone', 'delete photos one, two and three']) {
      expect(HaleyPictureEdits.isChange(t), isFalse, reason: t);
    }
    for (final t in ['delete the car', 'remove the man from this photo', 'get rid of the two people on the left', 'erase the text in the picture',
        'remove the one in the red shirt', 'make the cow purple']) {
      expect(HaleyPictureEdits.isChange(t), isTrue, reason: t);
    }
    for (final t in ['delete the car from this photo', 'remove the background', 'delete my last picture', 'move these photos to the left',
        'delete the last recording', 'delete my alarm', 'remove milk from my list', 'delete the photo note']) {
      expect(HaleyPhotoTrash(search: HaleyPhotoSearch()).wants(t), isFalse, reason: t);
    }
  });
}
