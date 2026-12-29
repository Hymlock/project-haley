import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_picture_edits.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/wake_image_tool.dart';

class FakeEngine implements PictureEngine {
  final calls = <List<PictureOp>>[];
  String status = 'OK';
  @override
  Future<PictureEditResult> apply(Uint8List bytes, List<PictureOp> ops) async {
    calls.add(ops);
    return PictureEditResult(status, status == 'OK' ? Uint8List.fromList([...bytes, ops.length]) : null);
  }
}

Uint8List px(int n) => Uint8List.fromList([n, n, n]);

class FakeChanger implements PictureChanger {
  String status = 'OK';
  final asked = <String>[];
  @override
  Future<({String status, Uint8List? bytes, String why})> change(Uint8List bytes, String wanted) async {
    asked.add(wanted);
    return status == 'OK'
        ? (status: 'OK', bytes: Uint8List.fromList([...bytes, 7]), why: '')
        : (status: status, bytes: null, why: status == 'NO_MODEL' ? 'models/flux2-klein-4b' : '');
  }
}

class _PendingChanger implements PictureChanger {
  _PendingChanger(this.pending);
  final Future<({String status, Uint8List? bytes, String why})> Function() pending;
  @override
  Future<({String status, Uint8List? bytes, String why})> change(Uint8List bytes, String wanted) => pending();
}


void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  test('image-to-image examples use the existing picture changer', () {
    final skill = HaleySkillBook.all.singleWhere((s) => s.id == 'studio.img2img');
    for (final words in skill.say) {
      expect(HaleyPictureEdits.isChange(words), isTrue, reason: words);
      expect(HaleyPictureEditor.namesEdit(words), isTrue, reason: words);
    }
  });

  List<String> ops(String t) => [for (final o in HaleyPictureEdits.parse(t) ?? <PictureOp>[]) o.toString()];

  test('spoken edits become operations', () {
    expect(ops('rotate it to the left'), ['rotate{degrees: 270}']);
    expect(ops('turn the picture upside down'), ['rotate{degrees: 180}']);
    expect(ops('crop it to a square'), ['crop{aspectW: 1, aspectH: 1}']);
    expect(ops('crop it 16 by 9'), ['crop{aspectW: 16, aspectH: 9}']);
    expect(ops('crop to the left half'), ['crop{right: 0.5}']);
    expect(ops('make it black and white'), ['grayscale{}']);
    expect(ops('make the picture brighter and more colourful'), ['brightness{amount: 0.2}', 'saturation{factor: 1.4}']);
    expect(ops('much more contrast'), ['contrast{factor: 1.6}']);
    expect(ops('resize it to 1024 pixels wide'), ['resize{width: 1024}']);
    expect(ops('make it half the size'), ['resize{scale: 0.5}']);
    expect(ops('flip it'), ['flip{axis: horizontal}']);
    expect(ops('clean up this photo for reading'), ['ocr_clean{}']);
    expect(ops('Hey Haley, please rotate it right then crop the edges'), ['rotate{degrees: 90}', 'crop{left: 0.1, top: 0.1, right: 0.9, bottom: 0.9}']);
  });

  test('ordinary requests are not picture edits', () {
    for (final t in ['turn left at the lights', 'what time is it', 'make me a picture of a cow', 'turn up the volume', 'open pandora']) {
      expect(HaleyPictureEdits.parse(t), isNull, reason: t);
    }
  });

  group('editor', () {
    late FakeEngine engine;
    late HaleyPictureBoard board;
    late HaleyPictureEditor editor;
    final kept = <String>[];

    setUp(() {
      kept.clear();
      engine = FakeEngine();
      board = HaleyPictureBoard(recent: (n) async => [for (var i = 0; i < n; i++) (bytes: px(i), label: 'cow $i')], keep: (b, l) async {
        kept.add(l);
        return true;
      });
      editor = HaleyPictureEditor(engine: engine, surface: () => board.surface);
    });


    test('a kept edit cannot replace the card after the owner switches pictures', () async {
      final started = Completer<void>();
      final settle = Completer<bool>();
      board = HaleyPictureBoard(
        recent: (_) async => [],
        keep: (_, _) { started.complete(); return settle.future; },
      );
      editor = HaleyPictureEditor(engine: engine, surface: () => board.surface);
      final original = px(1), neighbor = px(2);
      final other = board.show(neighbor, 'Neighbor');
      final edited = board.show(original, 'Original');
      final result = editor.answer('brighten it');
      await started.future.timeout(const Duration(seconds: 2));
      board.bringToFront(other);
      settle.complete(true);
      expect(await result, allOf(contains('saved a copy'), contains('did not replace')));
      expect(edited.bytes, same(original));
      expect(other.bytes, same(neighbor));
      expect(board.front, same(other));
    });

    test('locking during a model edit keeps neither its result nor a new image', () async {
      final started = Completer<void>();
      final settle = Completer<({String status, Uint8List? bytes, String why})>();
      editor = HaleyPictureEditor(engine: engine, surface: () => board.surface,
        changer: _PendingChanger(() { started.complete(); return settle.future; }));
      final original = px(1);
      final card = board.show(original, 'Original');
      var locked = false;
      final result = runZoned(() => editor.answer('make the cat purple'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
      await started.future.timeout(const Duration(seconds: 2));
      locked = true;
      settle.complete((status: 'OK', bytes: px(8), why: ''));
      expect(await result, contains('Unlock'));
      expect(card.bytes, same(original));
      expect(kept, isEmpty);
    });



    test('a delayed panel save does not overwrite a different preview', () async {
      const channel = MethodChannel('com.local.haley/generated_images');
      final started = Completer<void>();
      final receipt = Completer<Map<String, Object?>>();
      var nextId = 0;
      Map<String, Object?> item(String label) => {
        'id': 'g0000000001000-' + (++nextId).toRadixString(16).padLeft(8, '0'),
        'version': List.filled(64, 'a').join(),
        'label': label,
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'registerEdit');
        final label = (call.arguments as Map)['label'] as String;
        if (label == 'Original (brighter)') {
          started.complete();
          return receipt.future;
        }
        return item(label);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final tool = WakeImageTool();
      editor = HaleyPictureEditor(engine: engine, surface: () => tool.surface);
      expect(await tool.keepEdited(px(1), 'Original', show: true), true);
      final result = editor.answer('brighten it');
      await started.future.timeout(const Duration(seconds: 2));
      final next = px(2);
      expect(await tool.keepEdited(next, 'Next', show: true), true);
      receipt.complete(item('Original (brighter)'));
      expect(await result, allOf(contains('saved a copy'), contains('did not replace')));
      expect(tool.surface!.label, 'Next');
      expect(tool.surface!.bytes, same(next));
    });


    test('only takes a turn while a picture is shown', () async {
      expect(editor.wants('rotate it left'), isFalse);
      await board.answer('show my last two pictures');
      expect(editor.wants('rotate it left'), isTrue);
      expect(editor.wants('turn up the volume'), isFalse);
    });

    test('edits the front picture, keeps a new copy, and undo brings the old one back', () async {
      await board.answer('show my last two pictures');
      final front = board.front!;
      final before = front.bytes;
      expect(await editor.answer('rotate it left and make it brighter'), 'Done: rotated left and brighter. The original is kept too.');
      expect(kept.single, '${'cow 1'} (rotated left and brighter)');
      expect(front.bytes, isNot(before));
      expect(await editor.answer('undo'), startsWith('Undone'));
      expect(front.bytes, before);
      expect(kept, hasLength(1), reason: 'undo on a card does not make another copy');
    });

    test('undo and redo stay scoped to each card with original labels', () async {
      await board.answer('show my last two pictures');
      final first = board.inOrder[0], second = board.inOrder[1];
      final original = second.bytes;
      await editor.answer('rotate it left');
      final changed = second.bytes;
      board.bringToFront(first);
      expect(await editor.answer('undo the last picture edit'), contains('no picture edit'));
      expect(first.bytes, px(0));
      board.bringToFront(second);
      expect(await editor.answer('undo the last picture edit'), startsWith('Undone'));
      expect(second.bytes, original);
      expect(second.label, 'cow 1');
      expect(await editor.answer('redo picture edit'), startsWith('Redone'));
      expect(second.bytes, changed);
      expect(kept, ['cow 1 (rotated left)']);
      await editor.answer('undo');
      await editor.answer('crop it square');
      expect(await editor.answer('redo picture edit'), contains('no picture edit'));
    });

    test('named copies and comparison preserve the current card and its neighbours', () async {
      await board.answer('show my last two pictures');
      final other = board.inOrder.first;
      final front = board.front!;
      final original = front.bytes;
      final position = other.pos;
      await editor.answer('rotate it right');
      final changed = front.bytes;
      expect(await editor.answer('save the edited picture as Garden Copy'), contains('Garden Copy'));
      expect(kept.last, 'Garden Copy');
      expect(front.bytes, changed);
      expect(await editor.answer('save the edited picture as ../elsewhere'), contains('Nothing was saved'));
      expect(await editor.answer('save the edited picture as Test after I approve'), contains('No copy was saved.'));
      expect(await editor.answer('redo the crop, not the brightness change'), contains('not skip'));
      expect(engine.calls, hasLength(1));
      expect(board.wants('show the original side by side'), isFalse);
      expect(await editor.answer('show the original and the edited copy side by side'), contains('original is on the left'));
      expect(board.cards.value, hasLength(3));
      final comparison = board.cards.value[1];
      expect(comparison.bytes, original);
      expect(comparison.pos.dx, lessThan(front.pos.dx));
      expect(other.pos, position);
      expect(await editor.answer('show the original side by side'), contains('original is on the left'));
      expect(board.cards.value, hasLength(3));
      expect(kept, hasLength(2), reason: 'comparison never writes');
    });

    test('with no picture model in the build, a change is declined honestly', () async {
      await board.answer('show my last picture');
      final said = await editor.answer('make the cow purple');
      expect(said, contains('not in this build yet'));
      expect(said, isNot(contains('text assistant')));
      expect(engine.calls, isEmpty);
    });

    test('a change to what is in the picture goes to the picture model and is kept as a new copy', () async {
      final changer = FakeChanger();
      editor = HaleyPictureEditor(engine: engine, surface: () => board.surface, changer: changer);
      await board.answer('show my last picture');
      final before = board.front!.bytes;
      for (final ask in ['make the cow purple', 'remove the fence', 'add a red hat to the cow', 'replace the sky with a sunset']) {
        expect(editor.wants(ask), isTrue, reason: ask);
      }
      expect(await editor.answer('remove the fence'), startsWith('Here is the changed picture'));
      expect(changer.asked.single, 'remove the fence');
      expect(kept.single, 'cow 0 (remove the fence)');
      expect(board.front!.bytes, isNot(before));
      expect(await editor.answer('undo'), startsWith('Undone'));
      expect(board.front!.bytes, before);
    });

    test('the picture model missing from the phone is said plainly, with where its files go', () async {
      final changer = FakeChanger()..status = 'NO_MODEL';
      editor = HaleyPictureEditor(engine: engine, surface: () => board.surface, changer: changer);
      await board.answer('show my last picture');
      final before = board.front!.bytes;
      final said = await editor.answer('make the cow purple');
      expect(said, contains('not on this phone yet'));
      expect(said, contains('models/flux2-klein-4b'));
      expect(board.front!.bytes, before);
      expect(kept, isEmpty);
    });

    test('a failed edit leaves the picture unchanged', () async {
      await board.answer('show my last picture');
      engine.status = 'TOO_BIG';
      final before = board.front!.bytes;
      expect(await editor.answer('crop it to a square'), contains('too big'));
      expect(board.front!.bytes, before);
      expect(kept, isEmpty);
    });
  });

  group('picture board', () {
    late HaleyPictureBoard board;
    setUp(() => board = HaleyPictureBoard(recent: (n) async => [for (var i = 0; i < n; i++) (bytes: px(i), label: 'p$i')], keep: (_, _) async => true));

    test('cards are closed by voice by number, by kind or the one in front (owner, Dec 7)', () async {
      await board.answer('show my last 3 pictures');
      expect(board.wants('close picture 2'), isTrue);
      expect(await board.answer('close picture 2'), 'Closed picture 2.');
      expect(board.inOrder.map((c) => c.label), ['p0', 'p2']);
      expect(board.wants('close my picture'), isTrue);
      expect(await board.answer('close my picture'), 'Closed picture 2.');
      expect(await board.answer('close this card'), 'Closed picture 1.');
      expect(board.showing, isFalse);
      await board.answer('show my last 2 pictures');
      expect(await board.answer('close all the cards'), 'Closed them.');
    });

    test('a question about a numbered picture is answered from the picture, not sent elsewhere', () async {
      expect(board.wants('what is picture number 3'), isFalse, reason: 'no pictures on screen');
      await board.answer('open my last 4 pictures'.replaceFirst('open', 'show'));
      expect(board.wants('what is picture number 3'), isTrue);
      expect(await board.answer('what is picture number 3'), contains('Picture 3. It was made from: p2.'));
      final seen = <String>[];
      final looking = HaleyPictureBoard(
        recent: (n) async => [for (var i = 0; i < n; i++) (bytes: px(i), label: 'p$i')],
        keep: (_, _) async => true,
        describe: (bytes, q) async {
          seen.add(q);
          return 'A brown cow in a field.';
        },
      );
      await looking.answer('show my last four pictures');
      expect(await looking.answer('describe the second one'), 'Picture 2: A brown cow in a field.');
      expect(seen.single, contains('describe the second one'));
      expect(looking.wants('what is the weather'), isFalse);
      expect(looking.wants('what time is it'), isFalse);
    });

    test('show, arrange, bring forward, close and open by voice', () async {
      expect(board.wants('put them side by side'), isFalse, reason: 'nothing on screen yet');
      expect(await board.answer('show my last four pictures'), contains('4 newest pictures'));
      expect(board.cards.value, hasLength(4));
      expect(await board.answer('stack them'), 'Stacked.');
      expect(board.inOrder[1].pos.dx, greaterThan(board.inOrder[0].pos.dx));
      expect(await board.answer('put them side by side'), 'Side by side.');
      expect(await board.answer('bring the second one to the front'), 'Picture 2 is in front.');
      expect(board.front!.label, 'p1');
      expect(await board.answer('open the third one'), 'Opening picture 3.');
      expect(board.openRequest.value, 2);
      expect(await board.answer('close the first one'), 'Closed picture 1.');
      expect(board.cards.value, hasLength(3));
      expect(await board.answer('close them all'), 'Closed them.');
      expect(board.showing, isFalse);
    });

    test('touch moves a card and brings it to the front', () async {
      await board.answer('show my last three pictures');
      final first = board.inOrder.first;
      final x = first.pos.dx;
      board.move(first, const Offset(0.1, 0));
      expect(first.pos.dx, closeTo(x + 0.1, 1e-9));
      expect(board.front, first);
      board.zoom(first, 9);
      expect(first.scale, 2.5);
    });

    test('an empty library says so', () async {
      final empty = HaleyPictureBoard(recent: (_) async => [], keep: (_, _) async => true);
      expect(await empty.answer('show my last pictures'), contains('no pictures'));
    });
  });

  test('work table options by voice: size, back, duplicate, reset, make another, delete', () async {
    final made = <String>[];
    final board = HaleyPictureBoard(
        recent: (n) async => [for (var i = 0; i < n; i++) (bytes: px(i), label: 'cat $i')],
        keep: (_, _) async => true,
        makeAnother: (p) async {
          made.add(p);
          return 'Making another.';
        });
    await board.answer('show my last three pictures');
    expect(await board.answer('enlarge the second one'), 'Bigger: picture 2.');
    expect(board.inOrder[1].scale, 1.5);
    expect(await board.answer('reset the size of the second one'), contains('normal size'));
    expect(board.inOrder[1].scale, 1);
    expect(await board.answer('send the third one to the back'), 'Picture 3 is at the back.');
    expect(board.cards.value.first, board.inOrder[2]);
    expect(await board.answer('duplicate the first one'), 'Copied picture 1; the copy is picture 4.');
    expect(board.inOrder.last.bytes, board.inOrder.first.bytes);
    expect(await board.answer('make another one like the second one'), 'Making another.');
    expect(made.single, 'cat 1');
    expect(await board.answer('delete the first one'), contains('still in your picture library'));
    expect(board.cards.value, hasLength(3));
    expect(board.wants('delete that last recording'), isFalse, reason: 'the studio keeps its own words');
    expect(board.wants('show my pictures'), isFalse, reason: 'the numbered library list keeps that phrase');
    board.add([(bytes: px(9), label: 'new')]);
    expect(board.inOrder.first.scale, 1, reason: 'a new card joins without resetting the layout');
  });

  test('skill book entries', () {
    for (final (t, id) in [
      ('rotate the picture to the left', 'media.picture_adjust'), ('crop it to a square', 'media.picture_adjust'), ('make it black and white', 'media.picture_adjust'),
      ('show my last four pictures', 'media.picture_board'), ('put them side by side', 'media.picture_board'), ('close the second one', 'media.picture_board'),
      ('make a picture of a green rabbit', 'media.picture'),
    ]) {
      expect(HaleySkillBook.match(t)?.id, id, reason: t);
    }
  });
}
