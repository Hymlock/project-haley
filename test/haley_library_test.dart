import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_library.dart';
import 'package:private_agent/services/haley_library_voice.dart';
import 'package:private_agent/services/haley_storage.dart';

void main() {
  late Directory root;
  late HaleyLibrary lib;
  late HaleyLibraryVoice voice;
  var now = DateTime(2026, 12, 6, 15, 12);

  setUp(() {
    root = Directory.systemTemp.createTempSync('haley_lib');
    now = DateTime(2026, 12, 6, 15, 12);
    lib = HaleyLibrary(storageRoot: root, clock: () => now);
    voice = HaleyLibraryVoice(lib, clock: () => now);
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<String> say(String t) async {
    expect(voice.wants(t), isTrue, reason: t);
    return (await voice.answer(t))!;
  }

  test('saved items get readable names and keep their prompt, model and date', () async {
    final a = await lib.save(LibraryKind.pictures, [1, 2, 3], 'png', prompt: 'make a picture of a sunset over the lake', model: 'FLUX.2 klein 4B');
    expect(a.name, 'Sunset Over Lake.png');
    expect(a.file.path.replaceAll('\\', '/'), endsWith('Documents/Haley/Pictures/Landscapes/Sunset Over Lake.png'));
    final b = await lib.save(LibraryKind.pictures, [4, 5], 'png', prompt: 'a sunset over the lake');
    expect(b.name, 'Sunset Over Lake (2).png', reason: 'never overwrites');
    final c = await lib.save(LibraryKind.recordings, [9], 'm4a');
    expect(c.name, 'Haley recording, Dec 6 2026 3.12 PM.m4a');
    final all = await lib.items(LibraryKind.pictures);
    expect(all.map((i) => i.meta['model']), contains('FLUX.2 klein 4B'));
    expect(all.length, 2, reason: 'metadata files are not library items');
  });

  test('revoked export stops before writing and leaves existing documents alone', () async {
    final before = await lib.save(LibraryKind.documents, [1, 2, 3], 'csv', name: 'Light');
    await expectLater(lib.save(LibraryKind.documents, [9], 'csv', name: 'Light',
        stillCurrent: () => false), throwsStateError);
    expect(await before.file.readAsBytes(), [1, 2, 3]);
    expect((await lib.items(LibraryKind.documents)).map((item) => item.name), ['Light.csv']);
  });

  test('find by what it is about, and an overview of what takes space', () async {
    await lib.save(LibraryKind.pictures, List.filled(3000, 1), 'png', prompt: 'a red fox in the snow');
    now = now.add(const Duration(minutes: 5));
    await lib.save(LibraryKind.songs, List.filled(5000, 2), 'wav', prompt: 'a calm piano song about rain');
    expect(await say('find the picture I made of a fox'), startsWith('Found "Red Fox In Snow'));
    expect(await say('find my song about rain'), contains('Documents/Haley/Music'));
    expect(await say('find the video of my cat'), contains('could not find'));
    expect(await say('how much space is Haley using'), "Haley's library uses 8 KB: songs 5 KB, pictures 3 KB.");
    expect(await say('where are my files'), contains('Documents/Haley'));
    expect(Directory('${root.path}/Documents/Haley/Workflows').existsSync(), isTrue);
  });

  test('a cleanup yes never confirms an older permanent deletion', () async {
    final old = await lib.save(LibraryKind.songs, [4], 'wav');
    await lib.moveToTrash([old]);
    final unfinished = await lib.save(LibraryKind.documents, [9], 'part');
    await say("empty Haley's trash");
    expect(await say('clean up my storage'), contains('Say yes'));
    expect(await say('yes'), startsWith('Moved 1 file'));
    expect(unfinished.file.existsSync(), isFalse);
    expect((await lib.trashSize()).$1, 2);
    expect(voice.wants('yes'), isFalse);
  });

  test('a permanent deletion yes is not reusable for the prior cleanup', () async {
    final old = await lib.save(LibraryKind.songs, [4], 'wav');
    await lib.moveToTrash([old]);
    final unfinished = await lib.save(LibraryKind.documents, [9], 'part');
    await say('clean up my storage');
    await say("empty Haley's trash");
    expect(await say('yes'), contains('gone for good'));
    expect(voice.wants('yes'), isFalse);
    expect(unfinished.file.existsSync(), isTrue);
  });

  test('emptying requires fresh review when another item arrived', () async {
    final a = await lib.save(LibraryKind.songs, [4], 'wav');
    await lib.moveToTrash([a]);
    await say("empty Haley's trash");
    final b = await lib.save(LibraryKind.documents, [2], 'txt');
    await lib.moveToTrash([b]);
    expect(await say('yes'), contains('changed'));
    expect((await lib.trashSize()).$1, 2);
  });

  test('cleanup leaves changed files and the only remaining copy alone', () async {
    final keep = await lib.save(LibraryKind.songs, [4], 'wav');
    now = now.add(const Duration(minutes: 1));
    final dup = await lib.save(LibraryKind.songs, [4], 'wav');
    final partial = await lib.save(LibraryKind.documents, [9], 'part');
    await say('clean up my storage');
    await keep.file.delete();
    await partial.file.writeAsBytes([7, 8]);
    expect(await say('yes'), contains('changed'));
    expect(dup.file.existsSync(), isTrue);
    expect(partial.file.existsSync(), isTrue);
  });

  test('cleanup suggests, a yes moves to Haley\'s trash, emptying needs its own yes', () async {
    final keep = await lib.save(LibraryKind.pictures, [7, 7, 7], 'png', prompt: 'a cat');
    now = now.add(const Duration(minutes: 1));
    final dup = await lib.save(LibraryKind.pictures, [7, 7, 7], 'png', prompt: 'a cat again');
    File('${lib.folder(LibraryKind.songs).path}/half.wav.part')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    final asks = await say('clean up my storage');
    expect(asks, contains('1 empty or unfinished files'));
    expect(asks, contains('1 exact duplicates'));
    expect(asks, contains('Say yes'));
    expect(dup.file.existsSync(), isTrue, reason: 'nothing moves before yes');
    expect(await say('yes'), startsWith('Moved 2 files to Haley\'s trash'));
    expect(keep.file.existsSync(), isTrue);
    expect(dup.file.existsSync(), isFalse);
    expect(await say("what's in Haley's trash"), contains('2 files'));
    expect(await say("empty Haley's trash"), contains('Say yes to empty it'));
    expect(await say('no'), contains('left everything'));
    expect(lib.trash.existsSync(), isTrue);
    await say("empty Haley's trash");
    expect(await say('yes'), contains('gone for good'));
    expect(lib.trash.existsSync(), isFalse);
    expect(await say('clean up my storage'), contains('tidy'));
  });

  test('"save that song to my library" keeps the newest thing Haley made, with its prompt', () async {
    Uint8List wav(int seconds) {
      final b = Uint8List(44 + seconds * 1000);
      ByteData.sublistView(b).setUint32(28, 1000, Endian.little);
      return b;
    }

    final calls = <String>[];
    Future<Object?> images(String m, [Object? a]) async {
      calls.add('img $m');
      if (m == 'list') return [{'id': 'p1', 'version': 'v', 'label': 'a red fox', 'createdAt': 100}];
      return Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2]);
    }

    Future<Object?> audio(String m, [Object? a]) async {
      calls.add('aud $m');
      if (m == 'list') return [{'id': 'a1', 'version': 'v', 'label': 'a country song about trucks', 'createdAt': 200}];
      return wav(60);
    }

    voice = HaleyLibraryVoice(lib, latestMade: latestFromCatalogs(images: images, audio: audio));
    expect(await say('save that to my library'), startsWith('Kept it as "Country Song About Trucks.wav" in Documents/Haley/Music'));
    expect(await say('keep that picture'), contains('Documents/Haley/Pictures'));
    expect((await lib.items(LibraryKind.pictures)).single.prompt, 'a red fox');
    expect(await say('save the sound to my library'), contains('Documents/Haley/Music'), reason: 'a minute long is a song');
    voice = HaleyLibraryVoice(lib, latestMade: (_) async => null);
    expect(await say('keep that song'), contains('have not made a song'));
    expect(HaleyLibraryVoice(lib).wants('keep that song'), isFalse, reason: 'no catalogs, no claim');
    expect(voice.wants('keep it'), isFalse, reason: 'bare keep belongs to whatever is waiting for a yes');
  });

  test('deleting real files: one thing, a folder, or older than a time, each after a read-back and a yes', () async {
    final old = await lib.save(LibraryKind.pictures, List.filled(2000, 1), 'png', prompt: 'an old barn');
    old.file.setLastModifiedSync(now.subtract(const Duration(days: 20)));
    final song = await lib.save(LibraryKind.songs, List.filled(1000, 2), 'wav', prompt: 'a slow song');
    song.file.setLastModifiedSync(now.subtract(const Duration(days: 9)));
    final mid = await lib.save(LibraryKind.pictures, List.filled(1000, 3), 'png', prompt: 'a green hill');
    mid.file.setLastModifiedSync(now.subtract(const Duration(days: 2)));
    final fresh = await lib.save(LibraryKind.pictures, List.filled(1000, 4), 'png', prompt: 'a purple cow');

    // One thing: the newest of that kind, named, with its folder.
    final one = await say('delete that picture');
    expect(one, contains('Purple Cow'));
    expect(one, contains('1 file in Documents/Haley/Pictures/Animals'));
    expect(one, contains('Say yes to move it'));
    expect(fresh.file.existsSync(), isTrue, reason: 'nothing moves before yes');
    expect(await say('no'), contains('left everything'));
    expect(fresh.file.existsSync(), isTrue);
    expect(voice.wants('yes'), isFalse, reason: 'the no closed the question');

    // Older than a time, across folders; the owner's own wording too.
    final week = await say('delete everything older than a week');
    expect(week, contains('everything older than 1 week: 2 files in 2 folders ('));
    expect(await say('yes'), startsWith('Moved 2 files to Haley\'s trash'));
    expect(old.file.existsSync(), isFalse);
    expect(song.file.existsSync(), isFalse);
    expect(mid.file.existsSync(), isTrue);
    expect(await say("what's in Haley's trash"), contains('2 files'), reason: 'to the trash, not gone');
    expect(await say('delete everything longer than a week ago'), contains('Nothing in Haley\'s library is older than 1 week'));
    expect(await say('delete all my songs older than 3 days'), contains('among your songs'));

    // A yes that comes too late deletes nothing.
    expect(await say('clear out my pictures folder'), contains('everything: 2 files in '));
    now = now.add(const Duration(seconds: 91));
    expect(voice.wants('yes'), isFalse, reason: 'the question expired');
    expect(mid.file.existsSync(), isTrue);
    expect(fresh.file.existsSync(), isTrue);

    // A folder, asked again and answered in time.
    await say('clear out my pictures folder');
    expect(await say('yes'), startsWith('Moved 2 files'));
    expect(await lib.items(LibraryKind.pictures), isEmpty);
    expect(await say('empty the pictures folder'), contains('already empty'));
    expect(await say('clear out this folder'), startsWith('Which folder?'));
    expect(await say('delete that video'), contains('no video'));
  });

  test('ordinary requests are not library requests', () {
    for (final t in ['what time is it', 'find my phone', 'open pandora', 'show my last 3 pictures', 'take a picture', 'yes', 'delete my alarm', 'delete that note', 'clear my notifications', 'remove the timer']) {
      expect(voice.wants(t), isFalse, reason: t);
    }
  });
}
