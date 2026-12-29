import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_job_queue.dart';

/// Haley's screen and the windowless engine each run long jobs through HaleyHeadlessTurn; with
/// the shared queue they wait in one line on the model slot (audit, finding 4).
Directory _scratch() {
  final base = Platform.environment['HALEY_TEST_TMP'];
  final root = base == null ? Directory.systemTemp : Directory(base);
  root.createSync(recursive: true);
  return root.createTempSync('haley-turns-');
}

class _Engine {
  _Engine(Directory dir, String name, this.log) {
    queue = HaleyJobQueue(dir, owner: name);
    turn = HaleyHeadlessTurn(
      jobs: () async => queue,
      images: (m, [a]) async {
        log.add('$name img $m');
        if (m == 'available') return true;
        if (m == 'cancel') {
          picture?.complete(null);
          return null;
        }
        pictureJob = (a as Map)['jobId'] as String;
        picture = Completer<Object?>();
        final made = await picture!.future;
        return made;
      },
      audio: (m, [a]) async {
        if (m == 'songAvailable') return {'engine': true, 'models': true};
        if (m == 'available') return true;
        if (m == 'song') {
          log.add('$name song start');
          songJob = (a as Map)['jobId'] as String;
          song = Completer<Object?>();
          final made = await song!.future;
          log.add('$name song end');
          return made;
        }
        return null;
      },
      announce: news.add,
      quick: const [],
    );
  }

  final List<String> log;
  late final HaleyJobQueue queue;
  late final HaleyHeadlessTurn turn;
  final news = <Map<String, Object?>>[];

  /// The results announced, without the queue card's own updates ('run').
  List<Map<String, Object?>> get made => [for (final n in news) if (n['kind'] != 'run') n];
  String? pictureJob, songJob;
  Completer<Object?>? picture, song;
}

Future<void> until(bool Function() ok, {Duration limit = const Duration(seconds: 8)}) async {
  final end = DateTime.now().add(limit);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  // The maker's progress poll asks the native side every second; here it has none.
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late List<String> log;
  setUp(() {
    dir = _scratch();
    log = [];
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the OS.
    }
  });

  test('a picture asked in the app and a song asked from Home never run at once', () async {
    final app = _Engine(dir, 'app', log), home = _Engine(dir, 'home', log);
    expect((await app.turn.run('make a picture of a red fox'))['spoken'], startsWith('Making your picture'));
    final pictureId = app.turn.lastJob!.id;
    await until(() => log.contains('app img generate'));
    await home.turn.run('sing me a song about rain');
    final songId = home.turn.lastJob!.id;
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(log, isNot(contains('home song start')), reason: 'the model slot is taken by the picture');
    expect(home.turn.lastJob!.ahead, 1, reason: 'Home sees the app\'s job ahead of its own');

    app.picture!.complete({'id': 'p1', 'version': 'v1'});
    await app.turn.job;
    await until(() => log.contains('home song start'));
    home.song!.complete({'id': 's1', 'version': 'v2'});
    await home.turn.job;

    expect(app.pictureJob, pictureId);
    expect(home.songJob, songId);
    expect(app.made.single['job'], pictureId, reason: 'the job id stays with its result');
    expect(app.made.single['id'], 'p1');
    expect(home.made.single['job'], songId);
    final seen = {for (final j in await app.queue.view()) j.id: j};
    expect(seen[pictureId]!.state, JobState.done);
    expect(seen[pictureId]!.result!['id'], 'p1');
    expect(seen[songId]!.state, JobState.done);
    expect(seen[songId]!.result!['id'], 's1');
  });

  test('a job waiting on one screen is cancelled from the other and never starts', () async {
    final app = _Engine(dir, 'app', log), home = _Engine(dir, 'home', log);
    await app.turn.run('make a picture of a red fox');
    await until(() => log.contains('app img generate'));
    await home.turn.run('sing me a song about rain');
    final songId = home.turn.lastJob!.id;
    await until(() => home.turn.lastJob!.ahead == 1);

    expect((await app.queue.cancel(songId))!.state, JobState.cancelled);
    app.picture!.complete({'id': 'p1', 'version': 'v1'});
    await app.turn.job;
    await home.turn.job;
    expect(log, isNot(contains('home song start')));
    expect(await home.turn.lastJob!.news, containsPair('cancelled', true));
    expect(home.made, isEmpty, reason: 'a cancelled job is not announced as news');
  });

  test('a running job is stopped from the other screen through its own maker', () async {
    final app = _Engine(dir, 'app', log), home = _Engine(dir, 'home', log);
    await home.turn.run('make a picture of a lighthouse');
    final id = home.turn.lastJob!.id;
    await until(() => log.contains('home img generate'));
    expect((await app.queue.cancel(id))!.stopAsked, isTrue);
    await until(() => log.contains('home img cancel'));
    final out = await home.turn.lastJob!.news;
    expect(out['stopped'], isTrue);
    expect((await app.queue.view()).single.state, JobState.stopped);
  });

  test('a local cancel takes the job out of the shared line too', () async {
    final app = _Engine(dir, 'app', log), home = _Engine(dir, 'home', log);
    await app.turn.run('make a picture of a red fox');
    await until(() => log.contains('app img generate'));
    await app.turn.run('make a picture of a blue boat');
    final second = app.turn.lastJob!;
    await until(() => second.ahead == 1);
    expect(second.cancel(), isTrue);
    await home.turn.run('sing me a song about rain');
    await until(() => home.turn.lastJob!.ahead == 1);
    final seen = {for (final j in await home.queue.view()) j.id: j.state};
    expect(seen[second.id], JobState.cancelled);
    app.picture!.complete({'id': 'p1', 'version': 'v1'});
    await until(() => log.contains('home song start'));
    home.song!.complete({'id': 's1', 'version': 'v2'});
    await home.turn.job;
    await app.turn.job;
    expect(log.where((l) => l == 'app img generate'), hasLength(1));
  });

  test('a late stop cannot hide a native commit receipt', () async {
    final q = HaleyJobQueue(dir, owner: 'home');
    final mine = Completer<Object?>();
    var nativeEntered = false;
    final seen = <Map<String, Object?>>[];
    final reserved = <int>[];
    final h = HaleyHeadlessTurn(
      jobs: () async => q,
      pendingJobs: (n) async { reserved.add(n); },
      images: (m, [a]) async {
        if (m == 'available') return true;
        if (m != 'generate') return null;
        nativeEntered = true;
        return mine.future;
      },
      announce: seen.add,
      quick: const [],
    );
    await h.run('make a picture of a red fox');
    expect(reserved, [1]);
    final handle = h.lastJob!;
    await until(() => nativeEntered);
    await handle.stop();
    mine.complete({'id': 'already-saved', 'version': 'v1'});
    final result = await handle.news;
    await h.job;
    expect(result['id'], 'already-saved');
    expect(seen.single['id'], 'already-saved');
    expect((await q.view()).single.state, JobState.done);
    expect(reserved, [1, 0]);
  });

  test('without app storage no generator is started', () async {
    final news = <Map<String, Object?>>[];
    final h = HaleyHeadlessTurn(
      jobs: () async => null,
      images: (m, [a]) async => m == 'available' ? true : {'id': 'p9', 'version': 'v1', 'preview': Uint8List(4)},
      announce: news.add,
      quick: const [],
    );
    final result = await h.run('make a picture of a red fox');
    expect(result['working'], isNull);
    expect(result['spoken'], contains('Nothing was started'));
    expect(h.job, isNull);
    expect(news, isEmpty);
  });
}