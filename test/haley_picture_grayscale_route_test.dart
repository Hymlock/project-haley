import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';
import 'package:private_agent/services/haley_picture_edits.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/services/haley_photo_search.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const words = 'make the picture black and white';

  test('the exact edit is distinct from creating a new picture', () {
    expect(HaleyPictureEditor.namesEdit(words), isTrue);
    expect(HaleyPictureEdits.parse(words)?.single.op, 'grayscale');
    expect(HaleyImageVoiceIntent.fromOwnerTranscript(words), isNull);
    const newPicture = 'make a picture of a cat in black and white';
    expect(HaleyPictureEditor.namesEdit(newPicture), isFalse);
    expect(HaleyImageVoiceIntent.fromOwnerTranscript(newPicture), isA<GenerateLocalImage>());
  });

  test('app and wake use the native edit only on the front picture and keep a private copy', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    haleyPictureBoard.closeAll();
    addTearDown(haleyPictureBoard.closeAll);
    final sent = <Object?>[];
    final kept = <Object?>[];
    final original = Uint8List.fromList([1, 3, 2]);
    final edited = Uint8List.fromList([2, 2, 2]);
    final other = Uint8List.fromList([7, 5, 4]);
    h.answers['haley/picture_edit.apply'] = (args) {
      sent.add(args);
      return {'status': 'OK', 'bytes': edited};
    };
    h.answers['com.local.haley/generated_images.registerEdit'] = (args) {
      kept.add(args);
      return {'id': 'g1234567890123-0123abcd', 'version': 'a' * 64, 'label': 'Edited sample'};
    };
    await h.screen(words);
    expect(h.spoken, contains('no picture in front'));
    expect(sent, isEmpty);
    for (final run in [h.screen, h.card]) {
      haleyPictureBoard.closeAll();
      haleyPictureBoard.add([(bytes: other, label: 'Other'), (bytes: original, label: 'Selected')]);
      expect(haleyPictureBoard.front?.bytes, original);
      await run(words);
      expect(h.spoken, 'Done: black and white. The original is kept too.');
      expect(haleyPictureBoard.front?.bytes, edited);
      expect(haleyPictureBoard.inOrder.first.bytes, other);
      expect((sent.last as Map)['ops'], [{'op': 'grayscale'}]);
      expect((sent.last as Map)['bytes'], original);
      expect((kept.last as Map)['bytes'], edited);
    }
    await h.card(words, unlocked: false);
    expect(sent, hasLength(2));
    expect(kept, hasLength(2));
  });
  test('selected-photo editor cannot use stale source bytes or restore a revoked original', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final board = haleyPictureBoard;
    final oldShow = HaleyPhotoSearch.showOnTable;
    HaleyPhotoSearch.showOnTable = (photos) async { board.add(photos); };
    addTearDown(() { HaleyPhotoSearch.showOnTable = oldShow; board.closeAll(); });
    var allowed = true;
    var revokeOnEdit = false;
    var revokeOnModel = false;
    var edits = 0, changes = 0, writes = 0;
    final photo = Uint8List.fromList([8, 6, 5]);
    final edited = Uint8List.fromList([6, 6, 6]);
    h.answers['haley/media_library.photos'] = (_) => {
      'status': 'OK', 'items': [
        {'id': 42, 'name': 'Synthetic selected photo', 'taken': 20, 'photoVersion': 7, 'album': 'Fixture'},
      ],
    };
    h.answers['haley/media_library.photo'] = (_) =>
        {'status': 'OK', 'jpeg': photo, 'photoVersion': 7, 'stamp': 'fixture'};
    h.answers['haley/media_library.reviewPhotos'] = (args) {
      expect((args as Map)['versions'], {'42': 7});
      return allowed ? {'status': 'OK', 'verified': true} : {'status': 'NEEDS_PERMISSION'};
    };
    h.answers['haley/picture_edit.apply'] = (args) {
      edits++;
      expect((args as Map)['bytes'], photo);
      if (revokeOnEdit) allowed = false;
      return {'status': 'OK', 'bytes': edited};
    };
    h.answers['com.local.haley/generated_images.change'] = (args) {
      changes++;
      expect((args as Map)['bytes'], photo);
      if (revokeOnModel) allowed = false;
      return {'status': 'OK', 'bytes': edited};
    };
    h.answers['com.local.haley/generated_images.registerEdit'] = (_) {
      writes++;
      return {'id': 'g1234567890123-0123abcd', 'version': 'a' * 64, 'label': 'Edited sample'};
    };
    Future<void> show() async {
      allowed = true;
      board.closeAll();
      await h.screen('show my phone photos');
      expect(board.front?.label, 'Synthetic selected photo');
    }
    for (final run in [h.screen, h.card]) {
      await show();
      final was = (edits, changes, writes);
      allowed = false;
      for (final request in [words, 'save this photo as fixture', 'make the cow purple']) {
        await run(request);
        expect(h.spoken, contains('current access'), reason: request);
      }
      expect((edits, changes, writes), was);
      allowed = true;
      revokeOnEdit = true;
      await run(words);
      revokeOnEdit = false;
      expect(h.spoken, contains('current access'));
      expect((edits, changes, writes), (was.$1 + 1, was.$2, was.$3));
      expect(board.front?.bytes, photo);
      allowed = true;
      revokeOnModel = true;
      await run('make the cow purple');
      revokeOnModel = false;
      expect(h.spoken, contains('current access'));
      expect((changes, writes), (was.$2 + 1, was.$3));
      allowed = true;
      await run(words);
      expect(board.front?.bytes, edited);
      expect(writes, was.$3 + 1);
      allowed = false;
      await run('show original side by side');
      expect(h.spoken, contains('current access'));
      expect(board.cards.value, hasLength(1));
      await run('undo picture edit');
      expect(h.spoken, contains('current access'));
      expect(board.front?.bytes, edited);
      await run('save this picture as kept copy');
      expect(h.spoken, contains('Saved a new copy'));
      expect(writes, was.$3 + 2);
      allowed = true;
      await run('undo picture edit');
      expect(h.spoken, contains('Undone'));
      expect(board.front?.bytes, photo);
    }
  });

}
