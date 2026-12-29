import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_single_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// #1005 item 1: a long job asked by itself gets a run of one step, on the same job record
/// (never a second job), so the HaleyRuns card rule applies: 30 s, several steps, or overlap.
Directory _scratch() {
  final base = Platform.environment['HALEY_TEST_TMP'];
  final root = base == null ? Directory.systemTemp : Directory(base);
  root.createSync(recursive: true);
  return root.createTempSync('haley-single-');
}

class _Engine {
  _Engine(Directory dir, String name) {
    queue = HaleyJobQueue(dir, owner: name);
    turn = HaleyHeadlessTurn(
      jobs: () async => queue,
      images: (m, [a]) async {
        if (m == 'available') return true;
        if (m == 'cancel') {
          picture?.complete(null);
          return null;
        }
        picture = Completer<Object?>();
        return picture!.future;
      },
      audio: (m, [a]) async {
        if (m == 'songAvailable') return {'engine': true, 'models': true};
        if (m == 'available') return true;
        if (m == 'song') {
          song = Completer<Object?>();
          return song!.future;
        }
        return null;
      },
      announce: news.add,
      quick: const [],
    );
  }

  late final HaleyJobQueue queue;
  late final HaleyHeadlessTurn turn;
  final news = <Map<String, Object?>>[];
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
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final runs = HaleyRuns.instance;

  setUp(() {
    dir = _scratch();
    runs.resetForTest();
  });
  tearDown(() {
    runs.resetForTest();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the OS.
    }
  });

  void quickPictures() => SharedPreferences.setMockInitialValues({'haley_step_seconds_v1': '{"picture": 4, "song": 4}'});

  test('a long picture alone gets a card at once, on its own job, and settles done', () async {
    SharedPreferences.setMockInitialValues({});
    final home = _Engine(dir, 'home');
    HaleyRuns.jobs = () async => home.queue;
    final pushed = <HaleyRun>[];
    await home.turn.startLongJob('make a picture of a red fox');
    final job = home.turn.lastJob!;
    final ended = HaleySingleRun.track('make a picture of a red fox', job, push: pushed.add);
    await until(() => runs.runs.isNotEmpty && runs.runs.first.steps.single.job == job.id);
    final run = runs.runs.single;
    expect(run.shown, isTrue, reason: 'a picture is expected to take more than 30 s');
    expect(pushed, isNotEmpty);
    await until(() => home.picture != null);
    home.picture!.complete({'id': 'p1', 'version': 'v1'});
    expect(await ended, same(run));
    expect(run.over, isTrue);
    expect(run.steps.single.state, RunState.done);
    expect(run.steps.single.result!['id'], 'p1');
    expect((await home.queue.view()).map((j) => j.id), [job.id], reason: 'one job, no duplicate');
    expect(home.news.where((n) => n['id'] == 'p1'), hasLength(1), reason: 'the job announces itself once');
  });

  test('a quick single job waits for the 30 s rule; an overlapping one shows both', () async {
    quickPictures();
    final home = _Engine(dir, 'home');
    HaleyRuns.jobs = () async => home.queue;
    await home.turn.startLongJob('make a picture of a red fox');
    final first = home.turn.lastJob!;
    unawaited(HaleySingleRun.track('make a picture of a red fox', first, push: (_) {}));
    await until(() => runs.runs.length == 1);
    expect(runs.runs.single.shown, isFalse, reason: 'expected 4 s: no card before 30 s');

    await home.turn.startLongJob('sing me a song about rain');
    final second = home.turn.lastJob!;
    unawaited(HaleySingleRun.track('sing me a song about rain', second, push: (_) {}));
    await until(() => runs.runs.length == 2);
    expect(runs.runs.every((r) => r.shown), isTrue, reason: 'overlapping jobs both get the card');
    expect(runs.queue.map((r) => r.steps.single.job), [first.id, second.id]);
    expect((await home.queue.view()).map((j) => j.id).toSet(), {first.id, second.id});

    await until(() => home.picture != null);
    home.picture!.complete({'id': 'p1', 'version': 'v1'});
    await first.news;
    await until(() => home.song != null);
    home.song!.complete({'id': 's1', 'version': 'v2'});
    await second.news;
    await until(() => runs.runs.every((r) => r.over));
  });

  test('cancelling the job from the queue ends its row as cancelled', () async {
    SharedPreferences.setMockInitialValues({});
    final home = _Engine(dir, 'home');
    HaleyRuns.jobs = () async => home.queue;
    await home.turn.startLongJob('make a picture of a lighthouse');
    final job = home.turn.lastJob!;
    final ended = HaleySingleRun.track('make a picture of a lighthouse', job, push: (_) {});
    await until(() => home.picture != null && runs.runs.isNotEmpty);
    await home.queue.cancel(job.id);
    final run = (await ended)!;
    expect(run.over, isTrue);
    expect(run.steps.single.state, RunState.cancelled);
  });

  group('Home engine turn (hook in _try)', () {
    test('a picture asked alone from Home is on a run tied to its job', () async {
      SharedPreferences.setMockInitialValues({});
      final home = _Engine(dir, 'home');
      HaleyRuns.jobs = () async => home.queue;
      final out = await home.turn.run('make a picture of a red fox');
      expect(out['spoken'], startsWith('Making your picture'));
      final job = home.turn.lastJob!;
      await until(() => runs.runs.isNotEmpty);
      expect(runs.runs.single.steps.single.job, job.id);
      await until(() => home.picture != null);
      home.picture!.complete({'id': 'p1', 'version': 'v1'});
      await until(() => runs.runs.single.over);
      expect((await home.queue.view()).map((j) => j.id), [job.id]);
    });

    test('a step of a run of several does not get a second run', () async {
      SharedPreferences.setMockInitialValues({});
      final home = _Engine(dir, 'home');
      HaleyRuns.jobs = () async => home.queue;
      await home.turn.steps('make a picture of a red fox and then sing me a song about rain');
      await until(() => home.picture != null);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(runs.runs, hasLength(1));
      expect(runs.runs.single.steps, hasLength(2));
      home.picture!.complete({'id': 'p1', 'version': 'v1'});
      await until(() => home.song != null);
      home.song!.complete({'id': 's1', 'version': 'v2'});
      await until(() => runs.runs.single.over);
      expect(runs.runs, hasLength(1));
      expect(await home.queue.view(), hasLength(2));
    });
  });
}