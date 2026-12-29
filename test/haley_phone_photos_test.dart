// The phone's own photos by voice (owner, Dec 10): newest first on the picture table, by album,
// next and previous pages; and the picture in front as the source of a new one.
import 'dart:async';
import 'dart:typed_data';
import 'package:private_agent/services/haley_experience.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_picture_edits.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const library = MethodChannel('haley/media_library');
  final calls = <Map>[];
  final shown = <List<String>>[];
  late HaleyPhotoSearch photos;
  var rows = <(int, int)>[];
  var grant = true, revokeAfterRead = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    shown.clear();
    grant = true;
    revokeAfterRead = false;
    rows = [for (final id in [60, 50, 40, 30, 20, 10]) (id, id)];
    messenger.setMockMethodCallHandler(library, (call) async {
      final a = call.arguments as Map;
      if (call.method == 'reviewPhotos') {
        return grant ? {'status': 'OK', 'verified': true} : {'status': 'NEEDS_PERMISSION'};
      }
      if (call.method == 'photos') {
        calls.add(a);
        final before = (a['before'] as int?) ?? 1 << 30;
        final beforeTaken = a['beforeTaken'] as int?;
        final limit = a['limit'] as int;
        // Newest taken first, as MediaStore is asked to sort; the row id is not the order.
        final all = [for (final (id, taken) in rows) (id: id, taken: taken)]
          ..sort((x, y) => y.taken != x.taken ? y.taken.compareTo(x.taken) : y.id.compareTo(x.id));
        return {
          'status': 'OK',
          'items': [
            for (final r in all)
              if (beforeTaken == null ? r.id < before : (r.taken < beforeTaken || (r.taken == beforeTaken && r.id < before)))
                {'id': r.id, 'name': 'IMG_${r.id}.jpg', 'album': a['album'] == null ? 'Camera' : 'Screenshots', 'taken': r.taken, 'photoVersion': r.id},
          ].take(limit).toList(),
        };
      }
      if (revokeAfterRead && a['id'] == 10) {
        revokeAfterRead = false;
        grant = false;
      }
      return {'status': 'OK', 'jpeg': Uint8List.fromList([a['id'] as int]), 'photoVersion': a['id']};
    });
    photos = HaleyPhotoSearch(show: (p) async => shown.add([for (final x in p) x.label]));
  });

  test('the owner\'s words for the phone\'s photos are taken; made pictures and the Gallery app are not', () {
    for (final t in ['show my photos', 'show me my photos', 'open my camera roll', 'show my camera photos',
        'show me my last photo', 'show the last six photos on my phone', 'show my pictures from my phone',
        'browse my photo gallery', 'show my screenshots album', 'show me pictures of dogs', 'open my photos']) {
      expect(photos.wants(t), isTrue, reason: t);
    }
    for (final t in ['show my last four pictures', 'show me a picture of a dog', 'open gallery', 'open the gallery app', 'next', 'next one', 'more']) {
      expect(photos.wants(t), isFalse, reason: t);
    }
  });

  test('newest first, then older pages and back', () async {
    final a = await photos.answer('show my photos');
    expect(a!.spoken, startsWith('Here are your 4 newest photos'));
    expect(shown.last, ['IMG_60.jpg', 'IMG_50.jpg', 'IMG_40.jpg', 'IMG_30.jpg']);
    final b = await photos.answer('next photos');
    expect(b!.spoken, startsWith('Here are the next 2 photos'));
    expect(shown.last, ['IMG_20.jpg', 'IMG_10.jpg']);
    expect((await photos.answer('older photos'))!.spoken, 'There are no older photos.');
    await photos.answer('previous photos');
    expect(shown.last, ['IMG_60.jpg', 'IMG_50.jpg', 'IMG_40.jpg', 'IMG_30.jpg']);
    expect((await photos.answer('previous photos'))!.spoken, 'These are your newest photos.');
  });

  test('the next photo page cannot replace the board after photo access is revoked', () async {
    var cleared = 0;
    final previousClear = HaleyPhotoSearch.clearTable;
    HaleyPhotoSearch.clearTable = () { cleared++; };
    addTearDown(() => HaleyPhotoSearch.clearTable = previousClear);
    await photos.answer('show my photos');
    expect(shown.single, ['IMG_60.jpg', 'IMG_50.jpg', 'IMG_40.jpg', 'IMG_30.jpg']);
    expect(cleared, 1);

    revokeAfterRead = true;
    final denied = await photos.answer('next photos');
    expect(shown, hasLength(1), reason: 'No old JPEG should reach the picture table after revoke.');
    expect(cleared, 1, reason: 'Do not remove the prior page when the next cannot be opened.');
    expect(denied!.spoken, contains('access to your photos'));

    grant = true;
    await photos.answer('next photos');
    expect(shown.last, ['IMG_20.jpg', 'IMG_10.jpg']);
    expect(cleared, 2);
  });

  test('a count and an album are passed on', () async {
    await photos.answer('show the last six photos on my phone');
    expect(calls.last['limit'], 6);
    final a = await photos.answer('show my screenshots album');
    expect(calls.last['album'], 'screenshots');
    expect(a!.spoken, contains('from Screenshots'));
    expect((await photos.answer('show me my last photo'))!.spoken, startsWith('Here is your newest photo'));
  });

  test('photos by day', () async {
    photos.clock = () => DateTime(2026, 12, 10, 19);
    expect(photos.wants('show me the photos I took today'), isTrue);
    final a = await photos.answer('show me the photos I took today');
    expect(calls.last['from'], DateTime(2026, 12, 10).millisecondsSinceEpoch);
    expect(calls.last['to'], DateTime(2026, 12, 11).millisecondsSinceEpoch);
    expect(a!.spoken, contains('from today'));
    await photos.answer('show my pictures from yesterday');
    expect(calls.last['to'], DateTime(2026, 12, 10).millisecondsSinceEpoch);
  });

  test('last weekend, this morning and tonight have exact local time windows', () async {
    photos.clock = () => DateTime(2026, 12, 10, 19);
    Future<void> check(String say, DateTime from, DateTime until) async {
      expect(photos.wants(say), isTrue);
      final out = await photos.answer(say);
      expect(out, isNotNull);
      expect(calls.last['from'], from.millisecondsSinceEpoch);
      expect(calls.last['to'], until.millisecondsSinceEpoch);
    }
    await check('show photos from last weekend', DateTime(2026, 12, 5), DateTime(2026, 12, 7));
    await check('show photos from this morning', DateTime(2026, 12, 10), DateTime(2026, 12, 10, 12));
    await check('show photos I took tonight', DateTime(2026, 12, 10, 18), DateTime(2026, 12, 11));
  });


  test('both app and wake can continue a bounded search of local photo descriptions', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    await (await SharedPreferences.getInstance()).setBool(HaleyPhotoSearch.keyOn, true);
    h.answers['haley/knowledge.photoIndexState'] = (args) => {
      'status': 'OK', 'epoch': 'photos-fixture', 'enabled': true, 'count': 13,
      'verified': (args as Map?)?['verifyVersions'] != null,
    };
    h.answers['haley/knowledge.search'] = (_) => {'status': 'OK', 'hits': []};
    var olderReads = 0;
    h.answers['haley/knowledge.photoCandidates'] = (args) {
      final a = args as Map;
      expect(a['photoFence'], 'photos-fixture');
      final older = a['beforeKey'] == 'photo:50';
      if (older) olderReads++;
      return {
        'status': 'OK', 'epoch': 'photos-fixture',
        if (!older) 'next': {'key': 'photo:50', 'modified': 50},
        'hits': [
          {'key': older ? 'photo:20' : 'photo:50', 'kind': 'photo', 'photoVersion': 1,
            'name': older ? 'Older synthetic photo' : 'Newer synthetic photo',
            'folder': 'Camera', 'caption': older ? 'A red car.' : 'A sandy beach.'},
        ],
      };
    };
    h.answers['haley/semantic.score'] = (args) {
      final a = args as Map;
      expect(a['query'], 'scarlet automobile');
      final captions = a['texts'] as List;
      return [for (final caption in captions) caption == 'A red car.' ? .92 : .10];
    };
    h.answers['haley/media_library.photo'] = (args) {
      expect((args as Map)['id'], 20);
      return {'status': 'OK', 'photoVersion': 1, 'jpeg': Uint8List.fromList([1])};
    };
    final show = HaleyPhotoSearch.showOnTable;
    HaleyPhotoSearch.showOnTable = (_) async {};
    addTearDown(() => HaleyPhotoSearch.showOnTable = show);

    for (final run in [h.screen, h.card]) {
      await run('find the photo of scarlet automobile');
      expect(h.spoken, contains('Search older photo descriptions'));
      await run('search older photo descriptions');
      expect(h.spoken, contains('likely match in older photo descriptions'));
      expect(h.asked, isEmpty);
    }
    expect(olderReads, 2);
  });

  test('both app and wake use MediaStore for last weekend, not learned navigation', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final search = HaleyPhotoSearch.instance;
    final clock = search.clock;
    search.clock = () => DateTime(2026, 12, 10, 19);
    addTearDown(() => search.clock = clock);
    var reads = 0;
    h.answers['haley/media_library.photos'] = (args) {
      reads++;
      expect((args as Map)['from'], DateTime(2026, 12, 5).millisecondsSinceEpoch);
      expect(args['to'], DateTime(2026, 12, 7).millisecondsSinceEpoch);
      return {'status': 'OK', 'items': <Object>[]};
    };
    for (final run in [h.screen, h.card]) {
      await run('show photos from last weekend');
      expect(h.spoken, contains('no photos from last weekend'));
      expect(h.asked, isEmpty);
    }
    expect(reads, 2);
    await h.card('show photos from last weekend', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(reads, 2);
  });

  test('a superseded or locked photo lookup never publishes its old cards', () async {
    final old = Completer<void>();
    final started = Completer<void>();
    var lockNext = false;
    var locked = false;
    messenger.setMockMethodCallHandler(library, (call) async {
      final a = call.arguments as Map;
      if (call.method == 'reviewPhotos') return {'status': 'OK', 'verified': true};
      if (call.method == 'photos') {
        final waiting = a['album'] == 'screenshots';
        return {'status': 'OK', 'items': [
          {'id': waiting ? 10 : 20, 'name': waiting ? 'Stale fixture' : 'New fixture',
           'album': a['album'] ?? 'Camera', 'taken': 1, 'photoVersion': waiting ? 10 : 20},
        ]};
      }
      if (a['id'] == 10) {
        started.complete();
        await old.future;
      }
      if (lockNext) locked = true;
      return {'status': 'OK', 'jpeg': Uint8List.fromList([a['id'] as int]), 'photoVersion': a['id']};
    });
    final stale = photos.answer('show my screenshots album');
    await started.future;
    await photos.answer('show my photos');
    old.complete();
    expect((await stale)!.spoken, contains('ended'));
    expect(shown, [['New fixture']]);
    lockNext = true;
    final blocked = await runZoned(() => photos.answer('show my photos'),
        zoneValues: {HaleyExperience.lockedZoneKey: () => locked});
    expect(blocked!.spoken, contains('Unlock'));
    expect(shown, [['New fixture']]);
  });

  test('order is by when the photo was taken, not by its row; ties keep a stable page', () async {
    // 70 is a photo copied back from a backup: a new row, an old date. 15 and 16 share a date.
    rows = [(70, 5), (60, 60), (50, 50), (40, 40), (16, 30), (15, 30), (10, 10)];
    await photos.answer('show my photos');
    expect(shown.last, ['IMG_60.jpg', 'IMG_50.jpg', 'IMG_40.jpg', 'IMG_16.jpg']);
    await photos.answer('next photos');
    expect(shown.last, ['IMG_15.jpg', 'IMG_10.jpg', 'IMG_70.jpg']);
    expect(calls.last['beforeTaken'], 30);
    await photos.answer('previous photos');
    expect(shown.last, ['IMG_60.jpg', 'IMG_50.jpg', 'IMG_40.jpg', 'IMG_16.jpg']);
  });

  test('"next picture" with no photos open starts at the newest and says so', () async {
    for (final t in ['next picture', 'next photo', 'show me the next pictures', 'older photos', 'previous picture']) {
      expect(photos.wants(t), isTrue, reason: t);
      photos = HaleyPhotoSearch(show: (p) async => shown.add([for (final x in p) x.label]));
      final a = await photos.answer(t);
      expect(a!.spoken, startsWith('No photos were open, so I started with the newest.'), reason: t);
      expect(calls.last.containsKey('before'), isFalse, reason: t);
    }
    expect(shown.first, ['IMG_60.jpg']); // "next picture": one
    // Then it pages on from there.
    photos = HaleyPhotoSearch(show: (p) async => shown.add([for (final x in p) x.label]));
    await photos.answer('next picture');
    expect((await photos.answer('next picture'))!.spoken, startsWith('Here is the next photo'));
    expect(shown.last, ['IMG_50.jpg']);
  });

  test('the picture in front can be the source of a new one', () {
    for (final t in ['make a new picture from this photo with snow on the ground', 'use this photo to make a painting',
        'turn this photo into a cartoon', 'create an image based on this picture but at night']) {
      expect(HaleyPictureEdits.isChange(t), isTrue, reason: t);
    }
  });
}
