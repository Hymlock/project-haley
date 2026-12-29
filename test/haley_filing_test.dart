// From the moment something is made to the owner finding it again (owner, Dec 13): filed by itself,
// sorted and named, followed through renames and moves, never filed twice, never put back.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_filing.dart';
import 'package:private_agent/services/haley_library.dart';
import 'package:private_agent/services/haley_library_voice.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const files = MethodChannel('haley/files');
  late Directory phone, own;
  late HaleyLibrary lib;
  late HaleyFiling filing;
  late HaleyLibraryVoice voice;
  late List<Map<String, Object?>> pictures, audio;
  late Map<String, Uint8List> kept;
  var chosen = 'Documents/Haley';

  Uint8List body(int n) => Uint8List.fromList(List.generate(50 + n, (i) => (i * 7 + n) % 256));

  void picture(String id, String label, {DateTime? at}) {
    pictures.add({'id': id, 'version': 'v', 'label': label, 'createdAt': (at ?? DateTime(2026, 12, 13, 14, 5)).millisecondsSinceEpoch});
    kept['pictures:$id'] = body(kept.length + 1);
  }

  void sound(String id, String label, double seconds) {
    audio.add({'id': id, 'version': 'v', 'label': label, 'createdAt': DateTime(2026, 12, 13, 15).millisecondsSinceEpoch, 'seconds': seconds});
    kept['audio:$id'] = body(kept.length + 1);
  }

  HaleyFiling engine() => HaleyFiling(lib: lib, own: () async => own);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    chosen = 'Documents/Haley';
    phone = Directory.systemTemp.createTempSync('haley_phone');
    own = Directory.systemTemp.createTempSync('haley_own');
    pictures = [];
    audio = [];
    kept = {};
    messenger
      ..setMockMethodCallHandler(const MethodChannel('com.local.haley/generated_images'), (c) async => c.method == 'list' ? pictures : null)
      ..setMockMethodCallHandler(const MethodChannel('com.local.haley/generated_audio'), (c) async => c.method == 'list' ? audio : null)
      ..setMockMethodCallHandler(files, (c) async {
        if (c.method == 'chosenFolder') return chosen;
        if (c.method != 'copyIn') return null;
        final bytes = kept[c.arguments['from']]!;
        final to = File('${phone.path}/${c.arguments['path']}')..createSync(recursive: true);
        to.writeAsBytesSync(bytes);
        return {'size': bytes.length, 'sha': HaleyLibrary.shaOf(bytes)};
      });
    lib = HaleyLibrary(storageRoot: phone);
    filing = engine();
    voice = HaleyLibraryVoice(lib);
  });
  tearDown(() {
    for (final c in ['com.local.haley/generated_images', 'com.local.haley/generated_audio', 'haley/files']) {
      messenger.setMockMethodCallHandler(MethodChannel(c), null);
    }
    phone.deleteSync(recursive: true);
    own.deleteSync(recursive: true);
  });

  Future<List<String>> all() async => [for (final i in await lib.items()) '${lib.folderOf(i)}/${i.name}']..sort();
  Future<String> say(String t) async {
    expect(voice.wants(t), isTrue, reason: t);
    return (await voice.answer(t))!;
  }

  test('a picture, a Sentry photo, a song and a sound are filed by type and subject, and found by voice', () async {
    picture('g1', 'a picture of a deer in snow');
    picture('g2', 'Sentry photo 2026-12-13 14:05');
    sound('g3', 'a country song about trucks', 60);
    sound('g4', 'a door creaking', 4);
    await filing.sync();
    final at = await all();
    expect(at, contains('Documents/Haley/Pictures/Animals/Deer In Snow.png'));
    expect(at, contains('Documents/Haley/Pictures/Sentry/2026-12-13 14-05 Motion detected.png'));
    expect(at.where((p) => p.startsWith('Documents/Haley/Music/')), hasLength(1));
    expect(at.where((p) => p.startsWith('Documents/Haley/Sounds/')), hasLength(1));
    expect(await say('find the picture of the deer'), contains('Deer In Snow'));
    await filing.sync();
    expect(await all(), at, reason: 'nothing is filed twice');
  });

  test('rename and move, by another app and by voice: still found, and new things follow the owner', () async {
    picture('g1', 'a picture of a deer in snow');
    await filing.sync();
    // Another app renames the folder and the file inside it.
    Directory('${phone.path}/Documents/Haley/Pictures/Animals').renameSync('${phone.path}/Documents/Haley/Pictures/Wildlife');
    File('${phone.path}/Documents/Haley/Pictures/Wildlife/Deer In Snow.png').renameSync('${phone.path}/Documents/Haley/Pictures/Wildlife/Christmas.png');
    expect(await say('find the picture of the deer'), contains('Christmas.png'));
    picture('g5', 'a picture of a red fox');
    await filing.sync();
    expect((await all()).where((p) => p.contains('Wildlife')), hasLength(2));
    expect(Directory('${phone.path}/Documents/Haley/Pictures/Animals').existsSync(), isFalse);
    // Moved right out of Haley's folder.
    Directory('${phone.path}/Family').createSync();
    File('${phone.path}/Documents/Haley/Pictures/Wildlife/Christmas.png').renameSync('${phone.path}/Family/Christmas.png');
    expect(await say('find the picture of the deer'), contains('Family'));
    // By voice.
    expect(await say('rename the wildlife folder to forest friends'), contains('Forest Friends'));
    expect(await say('move the picture of the fox to favorites'), contains('Favorites'));
    expect(await say('find the picture of the fox'), contains('Favorites'));
    expect(await say('rename the picture of the fox to best fox'), contains('Best Fox.png'));
    expect(await say('find the picture of the fox'), contains('Best Fox.png'));
  });

  test('a copy the owner deletes stays deleted, also after a restart', () async {
    picture('g1', 'a picture of a deer in snow');
    await filing.sync();
    File('${phone.path}/Documents/Haley/Pictures/Animals/Deer In Snow.png').deleteSync();
    await engine().sync();
    expect(await all(), isEmpty);
  });

  test('another folder chosen: new things go there, earlier ones are still found', () async {
    picture('g1', 'a picture of a deer in snow');
    await filing.sync();
    chosen = 'My Stuff';
    picture('g5', 'a picture of a red fox');
    await filing.sync();
    final at = await all();
    expect(at.where((p) => p.startsWith('My Stuff/Pictures/')), hasLength(1));
    expect(at.where((p) => p.startsWith('Documents/Haley/')), hasLength(1));
  });

  test('what cannot be filed now waits and is filed later', () async {
    Object? refuse = PlatformException(code: 'failed', message: 'Unlock the phone to manage files');
    messenger.setMockMethodCallHandler(files, (c) async {
      if (c.method == 'chosenFolder') return chosen;
      if (refuse != null) throw refuse;
      final bytes = kept[c.arguments['from']]!;
      (File('${phone.path}/${c.arguments['path']}')..createSync(recursive: true)).writeAsBytesSync(bytes);
      return {'size': bytes.length, 'sha': HaleyLibrary.shaOf(bytes)};
    });
    picture('g1', 'a picture of a deer in snow');
    await filing.sync();
    expect(filing.trouble, contains('Unlock'));
    expect(await all(), isEmpty);
    refuse = null;
    await filing.sync();
    expect(filing.trouble, isNull);
    expect(await all(), hasLength(1));
  });

  test('bytes a maker hands over are kept until filed, and the same picture is not filed twice', () async {
    await filing.keep(LibraryKind.charts, body(3), 'png', name: 'Steps this week', source: 'Sensors', same: true);
    await filing.keep(LibraryKind.charts, body(3), 'png', name: 'Steps this week', source: 'Sensors', same: true);
    expect(await all(), ['Documents/Haley/Charts/Health/Steps this week.png']);
    expect(Directory('${own.path}/haley/outbox').listSync(), isEmpty);
  });

  test('what the camera and earlier builds left in the old places is moved in once, and may be put back', () async {
    final old = File('${phone.path}/Pictures/Haley/Haley photo 1.jpg')..createSync(recursive: true)..writeAsBytesSync(body(9));
    await filing.sync();
    expect(await all(), ['Documents/Haley/Pictures/Camera/Haley photo 1.jpg']);
    File('${phone.path}/Documents/Haley/Pictures/Camera/Haley photo 1.jpg').renameSync(old.path);
    await filing.sync();
    expect(old.existsSync(), isTrue, reason: 'the owner put it there');
  });

  test("the owner's own files in the folder they chose are found, never counted, tidied or deleted as Haley's", () async {
    chosen = 'My Stuff';
    for (final n in ['one', 'two']) {
      File('${phone.path}/My Stuff/Music/$n holiday tune.mp3')..createSync(recursive: true)..writeAsBytesSync(body(1));
    }
    await filing.sync();
    expect(await all(), isEmpty);
    expect(await lib.cleanupSuggestions(), isEmpty);
    expect(await say('find my song about holiday'), contains('holiday tune'));
  });

  test('one thing that can never be filed is said, does not hold up the rest, and is not tried for ever', () async {
    var tries = 0;
    final f = HaleyFiling(lib: lib, own: () async => own, sources: {
      'bad': () async => [Made('x', LibraryKind.charts, 'png', bytes: () async { tries++; return null; })],
      'good': () async => [Made('y', LibraryKind.charts, 'csv', name: 'Budget', bytes: () async => body(2))],
    });
    for (var i = 0; i < 9; i++) {
      await f.sync();
    }
    expect((tries, f.trouble, (await all()).length), (5, 'One thing I made could not be filed.', 1));
  });
}
