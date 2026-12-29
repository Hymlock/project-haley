import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_media_finder.dart';
import 'package:private_agent/services/haley_media_studio.dart';
import 'package:private_agent/services/haley_skill_book.dart';
import 'package:private_agent/services/haley_studio_edits.dart';

/// Stands in for record, FFmpeg Kit and the MediaStore channel: files are real (in a temp
/// folder), "FFmpeg" copies the input to the output and logs the arguments.
class FakeEngine implements StudioEngine {
  FakeEngine(this.dir);
  final Directory dir;
  final ffmpeg = <List<String>>[];
  final searched = <List<String>>[];
  List<Map<String, Object?>> library = [];
  String libraryStatus = 'OK';
  String? recording;
  bool micOk = true;
  bool ffmpegOk = true;
  double length = 60;

  @override
  Future<Directory> folder() async => dir;
  @override
  Future<bool> startRecording(String path) async {
    if (!micOk) return false;
    recording = path;
    return true;
  }

  @override
  Future<String?> stopRecording() async {
    final p = recording;
    if (p != null) File(p).writeAsBytesSync(List.filled(2000, 1));
    recording = null;
    return p;
  }

  @override
  Future<bool> runFfmpeg(List<String> args) async {
    ffmpeg.add(args);
    if (!ffmpegOk) return false;
    final input = args[args.indexOf('-i') + 1];
    File(args.last).writeAsBytesSync(File(input).readAsBytesSync());
    return true;
  }

  @override
  Future<double?> durationOf(String path) async => length;
  @override
  Future<Map<Object?, Object?>> librarySearch(List<String> words, String kind) async {
    searched.add(words);
    return {'status': libraryStatus, 'items': library};
  }

  @override
  Future<Map<Object?, Object?>> libraryImport(String uri, String dest) async {
    File(dest).writeAsBytesSync(List.filled(500, 2));
    return {'status': 'OK', 'path': dest};
  }
}

class HeldEngine extends FakeEngine {
  HeldEngine(super.dir);
  final started = Completer<void>(), release = Completer<void>();
  @override
  Future<bool> runFfmpeg(List<String> args) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    return super.runFfmpeg(args);
  }
}

class FakePlayer implements StudioPlayer {
  @override
  String? current;
  @override
  bool playing = false;
  @override
  Duration position = Duration.zero;
  @override
  Duration duration = const Duration(seconds: 60);
  @override
  Future<void> open(String path, {bool play = true}) async {
    current = path;
    playing = play;
    position = Duration.zero;
  }

  @override
  Future<void> play() async => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> seek(Duration to) async => position = to;
}

Map<String, Object?> song(String title, String? artist, {String file = 'x.mp3', String kind = 'audio', String? album}) =>
    {'uri': 'content://media/external/audio/media/${title.hashCode}', 'title': title, 'artist': artist, 'album': album, 'file': file, 'kind': kind, 'folder': 'Music/'};

void main() {
  late Directory dir;
  late FakeEngine engine;
  late FakePlayer player;
  late HaleyMediaStudio studio;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('haley_studio');
    engine = FakeEngine(dir);
    player = FakePlayer();
    studio = HaleyMediaStudio(engine: engine, player: player, clock: () => DateTime(2026, 12, 6, 5, 0));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<String> say(String t) async {
    expect(studio.wants(t), isTrue, reason: t);
    return (await studio.answer(t))!.spoken;
  }

  test('shared audio and video open exact independent copies without autoplay', () async {
    final audio = File('${dir.path}/sample.wav');
    final video = File('${dir.path}/sample.mp4');
    final wav = 'RIFF0000WAVEdata'.codeUnits;
    final mp4 = '0000ftypisom0000'.codeUnits;
    await audio.writeAsBytes(wav);
    await video.writeAsBytes(mp4);
    Future<bool> open(File file, String id, {bool video = false}) =>
        studio.openSharedCopy(id: id, path: file.path, title: 'Same display name',
            video: video, active: () => true);

    expect(await open(audio, 'aaaaaaaabbbb'), isTrue);
    final a = studio.current!;
    expect(a.path, isNot(audio.path));
    expect(a.isVideo, isFalse);
    expect(await File(a.path).readAsBytes(), wav);
    expect(await open(video, 'aaaaaaaacccc', video: true), isTrue);
    final b = studio.current!;
    expect(b.path, isNot(a.path));
    expect(b.isVideo, isTrue);
    expect(await File(b.path).readAsBytes(), mp4);
    expect(player.current, isNull, reason: 'opening does not start playback');

    expect(await open(audio, 'aaaaaaaabbbb'), isTrue);
    expect(studio.current!.path, a.path);
    expect(studio.items, hasLength(2));
    expect(await audio.readAsBytes(), wav);
    expect(await video.readAsBytes(), mp4);
    expect(engine.searched, isEmpty);
  });

  test('unsupported shared bytes and abandoned opens never reach Studio', () async {
    final bogus = File('${dir.path}/not_audio.mp3');
    await bogus.writeAsString('not binary media');
    const id = '000000000000';
    expect(await studio.openSharedCopy(id: id, path: bogus.path, title: 'not media',
        video: false, active: () => true), isFalse);
    await bogus.writeAsBytes('RIFF0000WAVEdata'.codeUnits);
    expect(await studio.openSharedCopy(id: id, path: bogus.path, title: 'gone',
        video: false, active: () => false), isFalse);
    expect(studio.presentation.value, isNull);
    expect(studio.items, isEmpty);
    expect(player.current, isNull);
  });

  group('owner acceptance: find and load a song by voice', () {
    test('"find and load This Must Be Love by Phil Collins into our audio studio" loads the one match', () async {
      engine.library = [
        song('This Must Be Love', 'Phil Collins', file: '04 This Must Be Love.mp3', album: 'Face Value'),
        song('In the Air Tonight', 'Phil Collins'),
        song('This Must Be the Place', 'Talking Heads'),
        song('Love Must Be Tough', 'Someone Else'),
      ];
      final said = await say('Hey Haley, find and load This Must Be Love by Phil Collins into our audio studio, please.');
      expect(said, startsWith('Loaded This Must Be Love by Phil Collins into the studio'));
      expect(engine.searched.single, containsAll(['must', 'be', 'love', 'phil', 'collins']));
      expect(studio.current!.title, 'This Must Be Love by Phil Collins');
      expect(File(studio.current!.path).existsSync(), isTrue);
      expect(studio.presentation.value?.item, studio.current, reason: 'the studio panel pops up');
    });

    test('tolerates mishearing and missing tags (file name only)', () async {
      engine.library = [song('', null, file: 'Phil Collins - This Must Be Luv.mp3')];
      expect(await say('load this must be love by phil collins into the studio'), startsWith('Loaded'));
    });

    test('several matches: asks which, then loads the one chosen', () async {
      engine.library = [
        song('This Must Be Love', 'Phil Collins', file: 'a.mp3'),
        song('This Must Be Love', 'Phil Collins', file: 'b.mp4', kind: 'video'),
      ];
      final ask = await say('find and load this must be love by phil collins into the studio');
      expect(ask, contains('Did you mean '));
      expect(ask, contains('(video)'));
      expect(studio.presentation.value!.choices, hasLength(2));
      expect(await say('the one by Phil Collins'), contains('More than one has that artist.'));
      expect(studio.current, isNull);
      expect(await say('the second one'), startsWith('Loaded This Must Be Love by Phil Collins'));
      expect(studio.current!.isVideo, isTrue);
    });

    test('no match: says so plainly and names where it looked', () async {
      engine.library = [song('In the Air Tonight', 'Phil Collins')];
      final said = await say('find and load This Must Be Love by Phil Collins into our audio studio');
      expect(said, contains('could not find "this must be love" by phil collins'));
      expect(said, contains('Music, Download, Recordings and Movies'));
      expect(said, contains('Android makes visible to Haley'));
      expect(said, isNot(contains('I searched every')));
      expect(studio.items, isEmpty);
    });

    test('without the permission it asks for it instead of guessing', () async {
      engine.libraryStatus = 'NEEDS_PERMISSION';
      expect(await say('load this must be love into the studio'), contains('Music and videos'));
    });
  });

  test('generated editor rejects stale versions; a touch edit keeps its exact source', () async {
    final g = HaleyMediaStudio(
      engine: engine, player: player,
      generatedList: () async => [{'id': 'rain', 'version': 'v2', 'label': 'Rain'}],
      generatedBytes: (_, __) async => Uint8List.fromList([1, 2, 3]),
    );
    expect(await g.openGenerated('rain', 'v1'), isFalse);
    expect(await g.openGenerated('rain', 'v2'), isTrue);
    expect(g.presentation.value?.fullScreen, isTrue);
    final original = g.current!;
    final capture = await File(original.path).readAsBytes();
    expect(await g.run(StudioAsk('gain', a: 3, itemPath: original.path)), contains('check for clipping'));
    expect(g.current?.parent, original.path);
    expect(await File(original.path).readAsBytes(), capture);
    expect(await g.run(StudioAsk('gain', a: 100, itemPath: original.path)), contains('between'));
    await g.run(const StudioAsk('undo'));
    expect(g.current?.path, original.path);
    await g.run(const StudioAsk('redo'));
    expect(g.current?.parent, original.path);
  });

  test('an edit shows as running while ffmpeg works (so Cancel edit can show), and as done after', () async {
    await say('start recording');
    await say('stop recording');
    final held = HeldEngine(dir);
    final s2 = HaleyMediaStudio(engine: held, player: player, clock: () => DateTime(2026, 12, 6, 5, 0));
    await s2.answer('start recording');
    await s2.answer('stop recording');
    final shownBusy = <bool>[];
    void seen() => shownBusy.add(s2.editBusy);
    s2.presentation.addListener(seen);
    final edit = s2.answer('fade it in for 2 seconds');
    await held.started.future;
    expect(shownBusy, contains(true), reason: 'shown as running before the edit ends');
    held.release.complete();
    await edit;
    s2.presentation.removeListener(seen);
    expect(s2.editBusy, isFalse);
  });

  test('record, stop, list, delete and bring back by voice', () async {
    expect(await say('Hey Haley, start recording'), startsWith('Recording.'));
    expect(studio.presentation.value!.recording, isTrue);
    expect(await say('stop recording'), 'Saved Recording 1, 1:00 long.');
    await say('start recording');
    await say('stop recording');
    expect(await say('show my recordings'), contains('2 items, 2 of them recordings'));
    expect(await say('delete that last recording'), contains('Move Recording 2'));
    expect(studio.items.last.title, 'Recording 2');
    expect(await say('confirm delete recording'), contains('Moved Recording 2 to the studio trash'));
    expect(studio.items, hasLength(1));
    expect(await say('undo delete'), 'Brought back Recording 2.');
    expect(studio.items, hasLength(2));
    engine.micOk = false;
    expect(await say('start recording'), contains('microphone'));
  });

  test('a history rename keeps both audio files and survives an index reload', () async {
    await say('start recording');
    await say('stop recording');
    final original = studio.items.single;
    final other = await File('${dir.path}/Rain.m4a').writeAsBytes([8, 9]);
    expect(await studio.renameRecording(original.path, 'Rain'), isTrue);
    expect(await other.readAsBytes(), [8, 9]);
    expect(await File(original.path).length(), 2000);
    final reopened = HaleyMediaStudio(engine: engine, player: player);
    final saved = (await reopened.loadItems()).single;
    expect(saved.title, 'Rain');
    expect(saved.path, original.path);
    expect(await reopened.renameRecording(other.path, 'Older recording'), isTrue);
    expect(reopened.items, hasLength(2));
    // Her other engine renames it; a later save here keeps that name.
    expect(await reopened.renameRecording(original.path, 'Storm'), isTrue);
    expect(await studio.renameRecording(other.path, 'Oldest'), isTrue);
    expect((await HaleyMediaStudio(engine: engine, player: player).loadItems()).map((i) => i.title), containsAll(['Storm', 'Oldest']));
  });

  test('undo never replaces a newer recording or an older trash entry', () async {
    await say('start recording');
    await say('stop recording');
    final old = studio.items.single;
    await File(old.path).writeAsBytes([1, 2, 3]);
    final previous = File('${dir.path}/.trash/${old.file}');
    await previous.parent.create(recursive: true);
    await previous.writeAsBytes([4, 5, 6]);
    await say('delete that last recording');
    await say('confirm delete recording');
    expect(await previous.readAsBytes(), [4, 5, 6]);
    await say('start recording');
    await say('stop recording');
    final recent = studio.items.single;
    expect(recent.path, old.path, reason: 'same timestamp with the test clock');
    await File(recent.path).writeAsBytes([7, 8, 9]);
    expect(await say('undo delete'), contains('Brought back'));
    expect(await File(recent.path).readAsBytes(), [7, 8, 9]);
    final restored = studio.items.singleWhere((e) => e.path != recent.path);
    expect(await File(restored.path).readAsBytes(), [1, 2, 3]);
    expect(restored.path, endsWith('.m4a'));
  });

  test('edits make new files and keep the original', () async {
    await say('start recording');
    await say('stop recording');
    final original = studio.current!;
    expect(await say('trim it to the first 30 seconds'), startsWith('Done: Recording 1, trimmed to 0:00 to 0:30'));
    expect(engine.ffmpeg.last, contains('atrim=start=0.000:end=30.000,asetpts=PTS-STARTPTS'));
    expect(File(original.path).existsSync(), isTrue);
    expect(await say('fade out over 5 seconds'), contains('5 second fade out'));
    expect(engine.ffmpeg.last, contains('afade=t=out:st=55.000:d=5.000'));
    expect(await say('normalize it'), contains('volume evened out'));
    expect(await say('convert it to mp3'), contains('as MP3'));
    expect(engine.ffmpeg.last, containsAllInOrder(['-c:a', 'libmp3lame']));
    expect(engine.ffmpeg.last.last, endsWith('.mp3'));
    expect(await say('cut out 0:10 to 0:20'), contains('cut out'));
    expect(await say('undo that'), startsWith('Showing'));
    engine.ffmpegOk = false;
    expect(await say('reverse it'), contains('the original is unchanged'));
  });

  test('join, extract audio from a video, play and seek', () async {
    for (var i = 0; i < 2; i++) {
      await say('start recording');
      await say('stop recording');
    }
    expect(await say('join the last two recordings'), 'Joined them into Recording 1 + Recording 2.');
    expect(engine.ffmpeg.last, contains('-filter_complex'));
    engine.library = [song('Beach day', null, file: 'beach.mp4', kind: 'video')];
    expect(await say('play the video of beach day'), contains('Playback started'));
    expect(player.playing, isTrue);
    expect(await say('extract the audio from this video'), contains('sound track'));
    expect(engine.ffmpeg.last, contains('-vn'));
    await say('play the last recording');
    expect(await say('go to 0:30'), 'At 0:30.');
    expect(await say('skip ahead 10 seconds'), 'At 0:40.');
    expect(await say('pause'), 'Paused.');
  });

  test('short phrases reach the studio only while it is in use', () {
    expect(studio.wants('pause'), isFalse);
    expect(studio.wants('skip ahead 10 seconds'), isFalse);
    for (final t in ['set a timer for 5 minutes', 'stop', 'pause the music', 'play some jazz', 'tell me about recording studios']) {
      expect(studio.wants(t), isFalse, reason: t);
    }
  });

  test('edit argument lists', () {
    expect(HaleyStudioEdits.convert('a.wav', 'b.flac'), ['-y', '-i', 'a.wav', '-vn', '-c:a', 'flac', 'b.flac']);
    expect(HaleyStudioEdits.extractAudio('v.mp4', 'v.m4a'), ['-y', '-i', 'v.mp4', '-vn', '-c:a', 'aac', '-b:a', '192k', 'v.m4a']);
    expect(HaleyStudioEdits.trim('v.mp4', 'o.mp4', 1, 2), contains('libx264'));
    expect(HaleyMediaFinder.score(const MediaWanted('this must be love', artist: 'phil collins'),
        MediaCandidate.fromMap(song('This Must Be the Place', 'Talking Heads'))), lessThan(0.6));
  });

  test('every studio function has a skill book entry', () {
    for (final (t, id) in [
      ('start recording', 'studio.record'), ('stop recording', 'studio.stop_recording'), ('show my recordings', 'studio.list'),
      ('delete that last recording', 'studio.delete'), ('find and load This Must Be Love by Phil Collins into our audio studio', 'studio.load'),
      ('trim it to the first 30 seconds', 'studio.trim'), ('fade out over 5 seconds', 'studio.fade'), ('normalize it', 'studio.normalize'),
      ('convert it to mp3', 'studio.convert'), ('join the last two recordings', 'studio.join'),
      ('extract the audio from this video', 'studio.extract_audio'), ('speed it up', 'studio.speed'), ('play the video of the beach', 'studio.video'),
    ]) {
      expect(HaleySkillBook.match(t)?.id, id, reason: t);
    }
  });

  test('pause, resume or cancel a running recording: she says so, it keeps recording; stop saves it (Dec 29)', () async {
    expect(await say('pause the recording'), 'I am not recording.');
    expect(await say('cancel my recording'), 'I am not recording.');
    expect(await say('stop my recording'), 'I am not recording.');
    expect(await say('start recording'), contains('Say "stop recording"'));
    for (final w in ['pause the recording', 'resume recording', 'cancel the recording', 'discard my recording']) {
      expect(await say(w), contains('It is still recording'), reason: w);
      expect(engine.recording, isNotNull, reason: '$w leaves the recorder running');
    }
    expect(await say('stop my recording'), startsWith('Saved Recording 1'));
    expect(engine.recording, isNull);
  });
}
