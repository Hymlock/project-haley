import 'dart:convert';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:private_agent/services/haley_pictures.dart';
import 'package:private_agent/widgets/haley_card_host.dart';
import 'package:private_agent/services/haley_card_talk.dart';
import 'package:private_agent/services/haley_picture_board.dart';
import 'package:private_agent/services/haley_scoped_card_layout.dart';
import 'package:private_agent/widgets/haley_picture_board_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==');

  HaleyPictureBoard board() {
    final b = HaleyPictureBoard(recent: (_) async => [], keep: (_, _) async => true);
    b.add([(bytes: png, label: 'From camera'), (bytes: png, label: 'Generated')]);
    return b;
  }

  test('recognizes global, audio-recording, and sound scopes as distinct jobs', () {
    final talk = CardTalk();
    final opened = [const CardRef('l:1', 'picture'), const CardRef('p:1', 'sound'),
      const CardRef('p:2', 'recording'), const CardRef('p:3', 'audio')];
    List<String> ids(String words) => [for (final c in talk.plan(words, opened, null)!.jobs.single.cards) c.key];
    expect(ids('organize'), ['l:1', 'p:1', 'p:2', 'p:3']);
    expect(ids('organize all'), ['l:1', 'p:1', 'p:2', 'p:3']);
    // "Audio" covers sound effects too since 8638f849 (Dec 27, organize exact card types); "sounds" stays only sounds.
    expect(ids('organize my audio into a grid'), ['p:1', 'p:2', 'p:3']);
    expect(ids('organize my sounds into a row'), ['p:1']);
    expect(ids('organize my pictures into a grid'), ['l:1']);
    expect(talk.plan('organize my sounds', [opened.first], null)?.say, 'There is no sound card open.');
  });

  test('picture-only voice organization leaves the file card and picture IDs intact', () async {
    final b = board();
    b.showFiles('/home/example');
    final file = b.inOrder.last;
    const occupied = Rect.fromLTRB(.02, .04, .49, .35);
    b.measuredCardBounds({file.id: occupied});
    final before = (file.pos, file.scale, file.turn, file.minimized);
    final ids = [for (final card in b.inOrder) card.id];
    expect(await b.answer('organize my pictures into a grid'), 'In a grid.');
    expect((file.pos, file.scale, file.turn, file.minimized), before);
    expect([for (final card in b.inOrder) card.id], ids);
    final pictures = b.inOrder.take(2).map(b.screenOf).toList();
    expect(pictures.first.overlaps(pictures.last), isFalse);
    expect(pictures.any((r) => r.overlaps(occupied)), isFalse);
  });

  test('a blocked layout leaves position, order, and scale unchanged', () async {
    final b = board()..showFiles('/home/example');
    b.measuredCardBounds({b.inOrder.last.id: const Rect.fromLTWH(0, 0, 1, 1)});
    final before = [for (final c in b.cards.value) (c.id, c.pos, c.scale)];
    expect(await b.answer('organize my pictures into a grid'), contains('Nothing was rearranged'));
    expect([for (final c in b.cards.value) (c.id, c.pos, c.scale)], before);
    expect(HaleyScopedCardLayout.plan(2, const [Rect.fromLTWH(0, 0, 1, 1)]), isNull);
  });

  group('real app-to-wake card handler', () {
    final native = [
      {'key': 'p:1', 'kind': 'sound', 'bounds': [.03, .08, .47, .35]},
      {'key': 'p:2', 'kind': 'song', 'bounds': [.52, .08, .96, .36]},
    ];
    Rect bounds(List values) => Rect.fromLTRB(values[0], values[1], values[2], values[3]);
    Future<Map<Object?, Object?>> send(String words, {List<List<double>> blocked = const []}) async {
      final b = haleyPictureBoard;
      final result = await HaleyCardHost.handle(MethodCall('talk', {
        'words': words, 'cards': native, 'order': ['p:1', ...b.inOrder.map((c) => 'l:${c.id}'), 'p:2'],
        'blocked': blocked,
      }));
      return result! as Map<Object?, Object?>;
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      haleyPictureBoard.closeAll();
      haleyPictureBoard.measuredCardBounds({});
      haleyPictureBoard.add([(bytes: png, label: 'Camera capture'), (bytes: png, label: 'Generated picture')]);
    });
    tearDown(haleyPictureBoard.closeAll);

    test('picture-only layout avoids the native sound and audio cards', () async {
      final result = await send('organize my pictures into a grid');
      expect(result['say'], 'In a grid.');
      expect(result['panel'], isEmpty, reason: 'the native cards do not move');
      final pictureSlots = haleyPictureBoard.inOrder.map(haleyPictureBoard.screenOf).toList();
      expect(pictureSlots[0].overlaps(pictureSlots[1]), isFalse);
      for (final slot in pictureSlots) {
        expect(native.any((other) => slot.overlaps(bounds(other['bounds']! as List))), isFalse);
      }
    });

    test('one global command produces non-overlapping slots on both surfaces', () async {
      final result = await send('organize all');
      final jobs = (result['panel'] as List).cast<Map>();
      expect(jobs.map((j) => (j['key'], j['act'])), [('p:1', 'place'), ('p:2', 'place')]);
      final cells = [...haleyPictureBoard.inOrder.map(haleyPictureBoard.screenOf),
        for (final job in jobs) bounds(job['rect'] as List)];
      for (var i = 0; i < cells.length; i++) {
        for (var j = i + 1; j < cells.length; j++) {
          expect(cells[i].overlaps(cells[j]), isFalse, reason: 'shared cell $i does not cover $j');
        }
      }
    });

    test('the live Office card keeps its place and size; the others go around it (Dec 29)', () async {
      const office = [.02, .08, .98, .55];
      final b = haleyPictureBoard;
      final result = await HaleyCardHost.handle(MethodCall('talk', {
        'words': 'organize all', 'cards': [...native, {'key': 'p:3', 'kind': 'office', 'bounds': office}],
        'order': ['p:1', ...b.inOrder.map((c) => 'l:${c.id}'), 'p:2', 'p:3'], 'blocked': const [],
      })) as Map<Object?, Object?>;
      final jobs = (result['panel'] as List).cast<Map>();
      expect(jobs.map((j) => j['key']), isNot(contains('p:3')), reason: 'the live page is never given a slot');
      final cells = [...b.inOrder.map(b.screenOf), for (final job in jobs) bounds(job['rect'] as List)];
      for (final cell in cells) {
        expect(cell.overlaps(bounds(office)), isFalse, reason: 'no card covers the live document');
      }
    });

    test('audio does not move pictures, sounds move only sounds, and no-fit changes nothing', () async {
      final b = haleyPictureBoard;
      final positions = b.inOrder.map((c) => (c.pos, c.scale, c.organizedHeight)).toList();
      final selected = await send('organize my audio in a grid');
      // "Audio" covers sound effects too since 8638f849 (Dec 27).
      expect((selected['panel'] as List).map((j) => j['key']), ['p:1', 'p:2']);
      final soundOnly = await send('organize my sounds in a grid');
      expect((soundOnly['panel'] as List).map((j) => j['key']), ['p:1']);
      expect(b.inOrder.map((c) => (c.pos, c.scale, c.organizedHeight)), positions);
      final failed = await send('organize all', blocked: [[0, 0, 1, 1]]);
      expect(failed['say'], contains('Nothing was rearranged'));
      expect(failed['panel'], isEmpty);
      expect(b.inOrder.map((c) => (c.pos, c.scale, c.organizedHeight)), positions);
    });
  });

  testWidgets('a scoped command moves its visible card without covering the other', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final b = board();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HaleyPictureBoardOverlay(board: b, attach: false))));
    await tester.pumpAndSettle();
    final first = find.byKey(ValueKey('card-face-${b.inOrder.first.id}'));
    final second = find.byKey(ValueKey('card-face-${b.inOrder.last.id}'));
    final stationary = tester.getRect(second);
    expect(await b.answer('organize picture one into a grid'), 'In a grid.');
    await tester.pumpAndSettle();
    expect(tester.getRect(second), stationary);
    expect(tester.getRect(first).overlaps(stationary), isFalse);
    expect(tester.takeException(), isNull);
  });
}
