// Photo search: photos described by the offline vision model go into the one knowledge index,
// and "find the photo of ..." shows the matches on the picture table. Channels are faked with the
// native methods' own shapes.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/device_semantic_scorer.dart';
import 'package:private_agent/services/charging_telemetry_service.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';
import 'package:private_agent/services/haley_learned_meaning.dart';
import 'package:private_agent/services/haley_photo_search.dart';
import 'package:private_agent/services/haley_skill_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const library = MethodChannel('haley/media_library');
  const vision = MethodChannel('com.local.haley/vision');
  const knowledge = MethodChannel('haley/knowledge');
  final index = <String, Map<Object?, Object?>>{};
  var described = 0;
  var locked = false;
  var photoGrant = true;
  var revokeAfterPhoto = false;
  var redCarVersion = 1;
  var enabled = false;
  var generation = 0;
  final shown = <String>[];

  test('a lagging charger sample cannot resurrect charging after unplug', () async {
    final power = ChargingTelemetryService.instance;
    const telemetry = MethodChannel('com.privateagent/accessibility');
    final entered = Completer<void>();
    final response = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(telemetry, (call) async {
      expect(call.method, 'getChargingTelemetry');
      entered.complete();
      return response.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(telemetry, null));
    final before = power.queryTelemetry();
    await entered.future;
    await power.handleNativeCall(const MethodCall('onPowerDisconnected', {'isCharging': false}));
    response.complete({'isCharging': true});
    expect(await before, isEmpty);
    expect(power.isCharging, isFalse);
  });

  testWidgets('a charging scan automatically continues the older page until power changes', (tester) async {
    final power = ChargingTelemetryService.instance;
    final photo = HaleyPhotoSearch();
    const plug = MethodCall('onPowerConnected', {'isCharging': true});
    const unplug = MethodCall('onPowerDisconnected', {'isCharging': false});
    var plugged = false;
    const telemetry = MethodChannel('com.privateagent/accessibility');
    messenger.setMockMethodCallHandler(telemetry, (call) async => {'isCharging': plugged});
    await power.handleNativeCall(unplug);
    addTearDown(() async {
      photo.detach();
      messenger.setMockMethodCallHandler(telemetry, null);
      await power.handleNativeCall(unplug);
    });
    messenger.setMockMethodCallHandler(library, (call) async {
      final a = call.arguments as Map;
      if (call.method == 'photos') {
        final before = (a['before'] as int?) ?? 1000;
        return {'status': 'OK', 'items': [
          for (var id = 171; id > 110; id--)
            if (id < before)
              {'id': id, 'name': 'Fixture $id', 'album': 'Fixture',
                'taken': id * 1000, 'photoVersion': 1},
        ].take(50).toList()};
      }
      return {'status': 'OK', 'jpeg': Uint8List.fromList([a['id'] as int]), 'photoVersion': 1};
    });
    messenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'ok';
      described++;
      return 'A synthetic photo caption.';
    });
    await photo.setOn(true);
    plugged = true;
    photo.attach();
    await power.handleNativeCall(plug);
    await tester.pump(const Duration(milliseconds: 1));
    expect(described, 30);
    await tester.pump(const Duration(seconds: 50));
    expect(described, 60, reason: 'One charging event should continue bounded productive batches.');
    expect(index.containsKey('photo:112'), isTrue);
    plugged = false;
    await power.handleNativeCall(unplug);
    await tester.pump(const Duration(minutes: 2));
    expect(described, 60, reason: 'Unplug stops the scheduled next batch.');
    expect(index.containsKey('photo:111'), isFalse);
  });

  testWidgets('opening Haley while already plugged in starts a bounded photo scan', (tester) async {
    final power = ChargingTelemetryService.instance;
    final photo = HaleyPhotoSearch();
    const telemetry = MethodChannel('com.privateagent/accessibility');
    const unplug = MethodCall('onPowerDisconnected', {'isCharging': false});
    await power.handleNativeCall(unplug);
    var measured = 0;
    messenger.setMockMethodCallHandler(telemetry, (call) async {
      expect(call.method, 'getChargingTelemetry');
      measured++;
      return {'isCharging': true};
    });
    addTearDown(() async {
      photo.detach();
      messenger.setMockMethodCallHandler(telemetry, null);
      await power.handleNativeCall(unplug);
    });
    await photo.setOn(true);
    await photo.attach();
    expect(enabled, isTrue);
    expect(power.isCharging, isTrue);
    expect(measured, 1);
    expect(described, 3);
    await tester.pump(const Duration(minutes: 2));
    expect(described, 3, reason: 'A completed scan does not repeatedly rerun.');
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    index.clear();
    described = 0;
    locked = false;
    photoGrant = true;
    revokeAfterPhoto = false;
    redCarVersion = 1;
    enabled = false;
    generation = 0;
    shown.clear();
    messenger.setMockMethodCallHandler(library, (call) async {
      final a = call.arguments as Map;
      if (locked) return {'status': 'LOCKED'};
      if (!photoGrant) return {'status': 'NEEDS_PERMISSION'};
      if (call.method == 'photos') {
        final before = (a['before'] as int?) ?? 1 << 30;
        return {
          'status': 'OK',
          'items': [
            for (final id in [30, 20, 10]) if (id < before)
              {'id': id, 'name': 'IMG_$id.jpg', 'album': 'Camera', 'taken': id * 1000, 'photoVersion': id == 30 ? redCarVersion : 1},
          ],
        };
      }
      final id = a['id'] as int;
      if (revokeAfterPhoto) {
        revokeAfterPhoto = false;
        photoGrant = false; // Android revoked the grant just after approving these bytes.
      }
      return {'status': 'OK', 'jpeg': Uint8List.fromList([id]), 'photoVersion': id == 30 ? redCarVersion : 1};
    });
    messenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'ok';
      described++;
      final id = ((call.arguments as Map)['image'] as Uint8List).first;
      return const {30: 'A red car parked on a street.', 20: 'A dog on a sandy beach.', 10: 'A birthday cake with candles.'}[id];
    });
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      final a = call.arguments as Map? ?? const {};
      if (call.method == 'setPhotoIndex') {
        enabled = a['enabled'] == true;
        generation++;
        await (await SharedPreferences.getInstance()).setBool('haley_photo_search', enabled);
        return {'status': 'OK'};
      }
      if (call.method == 'forgetPhotoIndex') {
        generation++;
        index.clear();
        return {'status': 'OK'};
      }
      if (call.method == 'photoIndexState') {
        if (locked) return {'status': 'LOCKED'};
        final asked = (a['ids'] as List? ?? const []).toSet();
        if (a['verifyVersions'] case final Map versions) {
          if (!enabled || a['photoFence'] != 'g$generation') return {'status': 'STALE'};
          if (!photoGrant) return {'status': 'NEEDS_PERMISSION'};
          for (final pair in versions.entries) {
            if (pair.value != (pair.key == '30' ? redCarVersion : 1)) return {'status': 'PHOTO_CHANGED'};
          }
          return {'status': 'OK', 'epoch': 'g$generation', 'verified': true};
        }
        return {
          'status': 'OK', 'enabled': enabled, 'epoch': 'g$generation', 'count': index.length,
          'versions': {
            for (final e in index.entries)
              if (asked.contains(e.key.substring(6))) e.key.substring(6): e.value['photoVersion'],
          },
        };
      }
      if (call.method == 'put') {
        if (!enabled || a['photoFence'] != 'g$generation') return {'status': 'STALE'};
        final current = a['key'] == 'photo:30' ? redCarVersion : 1;
        if (a['photoVersion'] != current) return {'status': 'PHOTO_CHANGED'};
        index[a['key'] as String] = a;
        return {'status': 'OK'};
      }
      if (call.method == 'photoCandidates') {
        expect(a['photoFence'], 'g$generation');
        if (!enabled || a['photoFence'] != 'g$generation') return {'status': 'STALE'};
        if (!photoGrant) return {'status': 'NEEDS_PERMISSION'};
        return {'status': 'OK', 'epoch': 'g$generation', 'hits': [
          for (final e in index.entries)
            {'key': e.key, 'name': e.value['name'], 'folder': e.value['folder'],
              'kind': e.value['kind'], 'photoVersion': e.value['photoVersion'],
              'caption': (e.value['chunks'] as List).join(' ')},
        ]};
      }
      if (call.method == 'search') {
        expect(a['photosOnly'], true);
        expect(a['photoFence'], 'g$generation');
        if (!photoGrant) return {'status': 'NEEDS_PERMISSION'};
        final words = (a['query'] as String).toLowerCase().split(' ');
        return {
          'status': 'OK',
          'hits': [
            for (final e in index.entries)
              if (words.where((w) => w.length > 2 && !const {'the', 'for', 'and'}.contains(w)).every((w) => '${(e.value['chunks'] as List).join(' ')}'.toLowerCase().contains(w)))
                {'key': e.key, 'name': e.value['name'], 'folder': e.value['folder'], 'kind': e.value['kind'],
                  'modified': 0, 'snippet': '', 'photoVersion': e.value['photoVersion']},
          ],
        };
      }
      if (call.method == 'prune') {
        index.removeWhere((k, _) => k.startsWith(a['prefix'] as String));
      }
      return {'status': 'OK'};
    });
  });
  tearDown(() {
    for (final c in [library, vision, knowledge]) {
      messenger.setMockMethodCallHandler(c, null);
    }
  });

  HaleyPhotoSearch make({SemanticBatch? meaning}) => HaleyPhotoSearch(
    photoMeaning: meaning,
    show: (pics) async => shown.addAll(pics.map((p) => p.label)),
  );

  test('off by default: nothing is looked at', () async {
    final s = make();
    expect(await s.describeNew(), contains('Photo search is off'));
    expect((await s.answer('find the photo of the red car'))!.spoken, contains('Photo search is off'));
    expect(described, 0);
  });

  test('describes new photos once, into the knowledge index, then finds them', () async {
    final s = make();
    await s.setOn(true);
    expect(await s.describeNew(), 'I looked at 3 new photos.');
    expect(index.keys, containsAll(['photo:30', 'photo:20', 'photo:10']));
    expect(index['photo:20']!['folder'], 'Photos/Camera');
    expect(await s.describeNew(), 'No new photos to look at.');
    expect(described, 3, reason: 'a photo is described once');
    final r = await s.answer('find the photo of the red car');
    expect(r!.spoken, 'Here is the photo of the red car, from Photos/Camera. Say "Search more photo descriptions" to keep looking.');
    expect(shown, ['IMG_30.jpg']);
    final none = await s.answer('search my photos for a giraffe');
    expect(none!.spoken, contains('no photo of a giraffe I can open'));
  });

  test('an edited photo does not inherit its old caption and can be described again', () async {
    final s = make();
    await s.setOn(true);
    expect(await s.describeNew(), 'I looked at 3 new photos.');
    redCarVersion = 2;
    await s.answer('find the photo of the red car');
    expect(shown, isEmpty, reason: 'an indexed match must refer to the same photo version');
    expect(await s.describeNew(max: 1), 'I looked at 1 new photo.');
    expect(described, 4);
    await s.answer('find the photo of the red car');
    expect(shown, ['IMG_30.jpg']);
  });

  test('a photo edited during captioning is not saved under the new revision', () async {
    final s = make();
    await s.setOn(true);
    final started = Completer<void>();
    final release = Completer<String>();
    messenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'ok';
      started.complete();
      return release.future;
    });
    final draft = s.describeNew(max: 1);
    await started.future.timeout(const Duration(seconds: 3));
    redCarVersion = 2;
    release.complete('A caption describing only the earlier version.');
    expect(await draft, contains('changed during the scan'));
    expect(index.containsKey('photo:30'), isFalse);
  });

  test('locked: nothing read, said plainly', () async {
    final s = make();
    await s.setOn(true);
    locked = true;
    expect(await s.describeNew(), 'Unlock your phone first.');
    expect(described, 0);
  });

  test('photo access revocation does not reveal an indexed match or open a card', () async {
    final s = make();
    await s.setOn(true);
    await s.describeNew();
    photoGrant = false;
    final response = await s.answer('find the photo of the red car');
    expect(response!.spoken, contains('Choose photo access'));
    expect(response.spoken, isNot(contains('Photos/Camera')));
    expect(shown, isEmpty);
  });

  test('a description held inside the model cannot restore the cleared photo index', () async {
    final s = make();
    await s.setOn(true);
    final started = Completer<void>();
    final release = Completer<String>();
    messenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'ok';
      started.complete();
      return release.future;
    });
    final indexing = s.describeNew(max: 1);
    await started.future.timeout(const Duration(seconds: 3));
    // An independent wrapper represents the other Flutter engine: _stop is not shared.
    final other = make();
    expect(await other.forget(), true);
    release.complete('A stale fixture caption.');
    expect(await indexing, isNot('I looked at 1 new photo.'));
    expect(index, isEmpty);
    expect(await s.described(), 0);
  });

  test('an index write failure is not counted as a described photo', () async {
    final s = make();
    await s.setOn(true);
    var writes = 0;
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      if (call.method == 'put') {
        writes++;
        return {'status': 'FAILED'};
      }
      final args = call.arguments as Map? ?? const {};
      if (args['verifyVersions'] is Map) {
        expect(args['photoFence'], 'fixture');
        return {'status': 'OK', 'epoch': 'fixture', 'verified': true};
      }
      return {'status': 'OK', 'epoch': 'fixture', 'enabled': true, 'versions': <String, int>{}};
    });
    expect(await s.describeNew(max: 1), contains('could not save'));
    expect(writes, 3, reason: 'this fixture exercises failing index writes after a valid grant');
    expect(await s.described(), 0);
  });

  test('forget removes every description', () async {
    final s = make();
    await s.setOn(true);
    await s.describeNew();
    await s.forget();
    expect(index, isEmpty);
    expect(await s.described(), 0);
  });

  test('a revoked photo grant after reading bytes stops a private search result before the table', () async {
    final s = make();
    await s.setOn(true);
    await s.describeNew();
    revokeAfterPhoto = true;
    final reply = await s.answer('find the photo of the red car');
    expect(shown, isEmpty, reason: 'no staged revision may reach the table after losing photo access');
    expect(reply?.spoken, contains('access to your photos'));
  });

  test('a revoked photo grant after reading bytes prevents a new caption pass', () async {
    final s = make();
    await s.setOn(true);
    revokeAfterPhoto = true;
    await s.describeNew();
    expect(described, 0);
    expect(index, isEmpty);
  });

  test('a repeated page does not loop or process the same photo again', () async {
    final s = make();
    await s.setOn(true);
    index['photo:30'] = {'photoVersion': 1};
    var pages = 0;
    messenger.setMockMethodCallHandler(library, (call) async {
      expect(call.method, 'photos');
      pages++;
      return {'status': 'OK', 'items': [
        if (pages < 4) {'id': 30, 'name': 'Repeat', 'taken': 30000, 'photoVersion': 1},
      ]};
    });
    expect(await s.describeNew(), contains('out of order'));
    expect(pages, 2);
    expect(described, 0);
  });

  test('a pass stops at its page budget, then a new pass reaches older unindexed photos', () async {
    final s = make();
    await s.setOn(true);
    final ids = [...List.generate(8, (i) => 100 - i), 30];
    for (final indexed in ids.take(8)) {
      index['photo:$indexed'] = {'photoVersion': 1};
    }
    var pages = 0;
    messenger.setMockMethodCallHandler(library, (call) async {
      final args = call.arguments as Map;
      if (call.method == 'photos') {
        pages++;
        final before = (args['before'] as int?) ?? 1 << 30;
        final next = ids.where((id) => id < before).take(1);
        return {'status': 'OK', 'items': [
          for (final id in next)
            {'id': id, 'name': 'IMG_$id.jpg', 'album': 'Camera', 'taken': id * 1000, 'photoVersion': 1},
        ]};
      }
      expect(args['id'], 30);
      return {'status': 'OK', 'jpeg': Uint8List.fromList([30]), 'photoVersion': 1};
    });
    expect(await s.describeNew(), contains('Photo scan paused'));
    expect(pages, 8);
    expect(described, 0);
    expect(await s.describeNew(), 'I looked at 1 new photo.');
    expect(described, 1);
    expect(index['photo:30'], isNotNull);
  });

  test('a query with no matching caption words can find related photos through the local encoder', () async {
    int batches = 0;
    final s = make(meaning: (query, keys, captions) async {
      batches++;
      expect(query, contains('scarlet automobile'));
      expect(keys.toSet().length, captions.length);
      return captions.map((c) => c.contains('red car') ? 0.79 : 0.15).toList();
    });
    await s.setOn(true);
    await s.describeNew();
    final reply = await s.answer('find the photo of the scarlet automobile');
    expect(batches, 1);
    expect(shown, ['IMG_30.jpg'], reason: reply?.spoken);
    expect(reply?.spoken, contains('likely match'));
    expect(reply?.result?['privateRead'], true);
  });


  test('an exact photo hit still allows continuing by meaning without repeating it', () async {
    var calls = 0;
    final s = make(meaning: (query, keys, captions) async {
      calls++;
      expect(query, 'red car');
      return captions.map((c) => c.contains('red car') ? .99 :
          c.contains('scarlet automobile') ? .91 : .10).toList();
    });
    await s.setOn(true);
    await s.describeNew();
    index['photo:20']!['chunks'] = ['A scarlet automobile by the pier.'];
    final exact = await s.answer('find the photo of red car');
    expect(shown, ['IMG_30.jpg']);
    expect(calls, 0, reason: 'exact-word hits stay fast and local');
    expect(exact?.spoken, contains('Search more photo descriptions'));

    final more = await s.answer('search more photo descriptions');
    expect(calls, 1);
    expect(more?.spoken, contains('likely match'));
    expect(shown, ['IMG_30.jpg', 'IMG_20.jpg']);
    expect(more?.result?['privateRead'], isTrue);

    expect((await s.answer('find the photo of red car'))?.spoken, contains('Search more photo descriptions'));
    generation++;
    final stale = await s.answer('search more photo descriptions');
    expect(stale?.spoken, contains('start a new photo search'));
    expect(calls, 1, reason: 'do not search after Android photo scope changes');
  });

  test('continuation shows all likely matches on the final caption page', () async {
    final lengths = <int>[];
    final s = make(meaning: (_, keys, captions) async {
      lengths.add(captions.length);
      return keys.map((key) => int.parse(key.split(':')[3]) / 100).toList();
    });
    await s.setOn(true);
    for (final id in [99, 98, 97, 96, 95]) {
      final key = 'photo:' + id.toString();
      index[key] = {'name': 'IMG_' + id.toString() + '.jpg', 'folder': 'Camera',
        'kind': 'photo', 'photoVersion': 1, 'chunks': ['A red car next to a fence.']};
    }
    final first = await s.answer('find the photo of scarlet automobile');
    expect(shown, ['IMG_99.jpg', 'IMG_98.jpg', 'IMG_97.jpg', 'IMG_96.jpg']);
    expect(first?.spoken, contains('Search more photo descriptions'));
    final second = await s.answer('search more photo descriptions');
    expect(second?.spoken, contains('likely match'));
    expect(shown, ['IMG_99.jpg', 'IMG_98.jpg', 'IMG_97.jpg', 'IMG_96.jpg', 'IMG_95.jpg']);
    expect(lengths, [5, 1]);
    await s.answer('search more photo descriptions');
    expect(shown.toSet().length, 5);

    await s.answer('find the photo of scarlet automobile');
    generation++;
    await s.answer('search more photo descriptions');
    expect(lengths, [5, 1, 5], reason: 'a changed grant may not resume a cursor');

    await s.answer('find the photo of scarlet automobile');
    index['photo:95']!['photoVersion'] = 2;
    final changed = await s.answer('search more photo descriptions');
    expect(changed?.spoken, contains('Those photo descriptions changed'));
    expect(lengths, [5, 1, 5, 5], reason: 'a changed page is not silently carried forward');
  });

  test('older caption search reaches a match beyond the first bounded meaning batch', () async {
    await (await SharedPreferences.getInstance()).setBool(HaleyPhotoSearch.keyOn, true);
    final cursors = <Object?>[];
    var epoch = 'fixture';
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      final a = (call.arguments as Map?) ?? const {};
      if (call.method == 'photoIndexState') {
        return {'status': 'OK', 'epoch': epoch, 'count': 13, 'verified': a['verifyVersions'] != null};
      }
      if (call.method == 'search') return {'status': 'OK', 'hits': []};
      if (call.method == 'photoCandidates') {
        expect(a['photoFence'], epoch);
        cursors.add(a['beforeKey']);
        final first = a['beforeKey'] == null;
        if (!first) expect(a['beforeModified'], 120000);
        return {
          'status': 'OK', 'epoch': epoch,
          if (first) 'next': {'key': 'photo:120', 'modified': 120000},
          'hits': [
            for (final id in first ? List.generate(12, (i) => 131-i) : [30])
              {'key': 'photo:$id', 'name': 'IMG_$id.jpg', 'folder': 'Camera', 'kind': 'photo',
                'photoVersion': 1, 'caption': first ? 'A dog on a sandy beach.' : 'A red car.'},
          ],
        };
      }
      fail('Unexpected private photo operation: ${call.method}');
    });
    final batchSizes = <int>[];
    final s = make(meaning: (query, keys, captions) async {
      expect(query, 'scarlet automobile');
      batchSizes.add(keys.length);
      expect(keys.length, lessThanOrEqualTo(12));
      return captions.map((caption) => caption.contains('red car') ? .91 : .13).toList();
    });
    final first = await s.answer('find the photo of scarlet automobile');
    expect(first?.spoken, contains('Search older photo descriptions'));
    expect(shown, isEmpty);
    expect(s.looksOnly('search older photo descriptions'), true);
    final second = await s.answer('search older photo descriptions');
    expect(second?.spoken, contains('likely match'));
    expect(shown, ['IMG_30.jpg']);
    expect(cursors, [null, 'photo:120']);
    expect(batchSizes, [12, 1]);
    await s.answer('find the photo of scarlet automobile');
    epoch = 'changed-scope';
    final stale = await s.answer('search older photo descriptions');
    expect(stale?.spoken, contains('start a new photo search'));
    expect(cursors, [null, 'photo:120', null]);
  });

  test('an unavailable local photo index is not reported as no matching photos', () async {
    await (await SharedPreferences.getInstance()).setBool(HaleyPhotoSearch.keyOn, true);
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      if (call.method == 'photoIndexState') return {'status': 'OK', 'epoch': 'synthetic'};
      if (call.method == 'search') return {'status': 'FAILED'};
      fail('An unavailable index must not be treated as a zero-result search.');
    });
    final s = make(meaning: (_, _, _) async => throw StateError('Ranking must not run'));
    final reply = await s.answer('find the photo of the red car');
    expect(reply?.spoken, contains('could not check the local photo index'));
    expect(shown, isEmpty);
  });

  test('a partial word match is reranked or labeled partial, never confirmed', () async {
    final redRows = [
      {'key': 'photo:30', 'name': 'IMG_30.jpg', 'folder': 'Camera', 'kind': 'photo',
        'photoVersion': 1, 'partialMatch': true, 'caption': 'A red umbrella on a street.'},
      {'key': 'photo:10', 'name': 'IMG_10.jpg', 'folder': 'Camera', 'kind': 'photo',
        'photoVersion': 1, 'partialMatch': true, 'caption': 'A crimson racing automobile.'},
    ];
    messenger.setMockMethodCallHandler(knowledge, (call) async {
      final a = (call.arguments as Map?) ?? const {};
      if (call.method == 'photoIndexState') {
        return {'status': 'OK', 'epoch': 'partial', 'verified': a['verifyVersions'] != null};
      }
      if (call.method == 'search' || call.method == 'photoCandidates') {
        return {'status': 'OK', 'epoch': 'partial', 'hits': redRows};
      }
      return null;
    });
    await (await SharedPreferences.getInstance()).setBool(HaleyPhotoSearch.keyOn, true);
    var attempts = 0;
    var local = true;
    final s = make(meaning: (_, _, captions) async {
      attempts++;
      expect(captions.last, contains('automobile'));
      return local ? [.10, .90] : [.10, .10];
    });
    const request = 'find the photo of the red automobile';
    final supported = await s.answer(request);
    expect(attempts, 1, reason: 'one color word does not make this a complete match');
    expect(shown, ['IMG_10.jpg']);
    expect(supported?.spoken, contains('likely match'));
    shown.clear();
    local = false;
    final limited = await s.answer(request);
    expect(attempts, 2);
    expect(shown, ['IMG_30.jpg', 'IMG_10.jpg']);
    expect(limited?.spoken, contains('match only part of your description'));
    expect(limited?.spoken, isNot(contains('best match')));
    expect(limited?.result?['privateRead'], isTrue);
  });

  test('a late local photo rank cannot show after descriptions are forgotten', () async {
    final started = Completer<void>();
    final done = Completer<List<double>>();
    final s = make(meaning: (_, _, _) {
      started.complete();
      return done.future;
    });
    await s.setOn(true);
    await s.describeNew();
    final pending = s.answer('find the photo of the scarlet automobile');
    await started.future.timeout(const Duration(seconds: 2));
    final otherEngine = make();
    expect(await otherEngine.forget(), true);
    done.complete([0.79, 0.15, 0.15]);
    expect((await pending)?.spoken, contains('ended'));
    expect(shown, isEmpty);
  });

  test('an unavailable local encoder does not invent a photo match', () async {
    var attempted = 0;
    final s = make(meaning: (_, _, _) async {
      attempted++;
      throw StateError('No local model');
    });
    await s.setOn(true);
    await s.describeNew();
    expect((await s.answer('find the photo of the scarlet automobile'))?.spoken, contains('found no photo'));
    expect(shown, isEmpty);
    expect((await s.answer('find the photo of the red car'))?.spoken, contains('Here is the photo'));
    expect(shown, ['IMG_30.jpg']);
    expect(attempted, 1, reason: 'the unavailable encoder was tried only for the lexical miss');
  });

  test('its words do not take picture-making requests, and the skill book finds it', () {
    final s = make();
    expect(s.wants('find the photo of the red car'), isTrue);
    expect(s.wants("where's the picture with the dog"), isTrue);
    expect(s.wants('look through my photos'), isTrue);
    expect(s.wants('show me a picture of a cat'), isFalse);
    expect(HaleyImageVoiceIntent.fromOwnerTranscript('show me a picture of a cat'), isA<GenerateLocalImage>());
    expect(HaleySkillBook.match('find the photo of the red car')?.id, 'media.photo_search');
    // Learned meaning ("open my photos") answers ahead of it in the voice routes; it must not take these.
    for (final t in ['find the photo of the red car', 'search my photos for the beach', 'look through my photos']) {
      expect(HaleyLearnedMeaning.instance.wants(t), isFalse, reason: t);
    }
  });
}
