import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_job_queue.dart';

/// The one shared job queue (audit, finding 4): two engines on one store, a cancel from
/// the other side, and an engine that dies in the middle.
Directory _scratch() {
  final base = Platform.environment['HALEY_TEST_TMP'];
  final root = base == null ? Directory.systemTemp : Directory(base);
  root.createSync(recursive: true);
  return root.createTempSync('haley-jobs-');
}

void main() {
  late Directory dir;
  var clock = 1000000;
  int now() => clock;

  setUp(() {
    dir = _scratch();
    clock = 1000000;
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the OS.
    }
  });

  test('two engines share one line on the model slot, in the order asked', () async {
    final app = HaleyJobQueue(dir, owner: 'app', now: now);
    final home = HaleyJobQueue(dir, owner: 'home', now: now);
    expect((await app.submit(id: 'a1', kind: 'picture')).ahead, 0);
    expect((await home.submit(id: 'h1', kind: 'song')).ahead, 1);
    expect((await app.submit(id: 'a2', kind: 'picture')).ahead, 2);
    expect((await app.submit(id: 'a1', kind: 'picture')).seq, 1, reason: 'the same id is the same job');

    expect((await app.claim('a1'))!.state, JobState.running);
    final waiting = await home.claim('h1');
    expect(waiting!.state, JobState.queued, reason: 'one runner on the model slot');
    expect(waiting.ahead, 1);
    expect((await app.claim('a2'))!.state, JobState.queued, reason: 'a2 was asked after h1');
    expect(() => home.claim('a2'), throwsStateError, reason: 'only the asking engine runs a job');

    await app.finish('a1', JobState.done, result: {'kind': 'picture', 'id': 'p-7', 'version': 1});
    expect((await app.claim('a2'))!.state, JobState.queued, reason: 'h1 is next');
    expect((await home.claim('h1'))!.state, JobState.running);
    await home.finish('h1', JobState.done, result: {'kind': 'audio', 'id': 's-3'});
    expect((await app.claim('a2'))!.state, JobState.running);

    final seen = await home.view();
    final a1 = seen.firstWhere((j) => j.id == 'a1');
    expect(a1.state, JobState.done);
    expect(a1.result, {'kind': 'picture', 'id': 'p-7', 'version': 1}, reason: 'the job id leads to that exact result');
    expect([for (final j in seen) j.id], ['a2', 'h1', 'a1'], reason: 'newest first');
  });

  test('progress follows the exact owner and never completes a job', () async {
    final app = HaleyJobQueue(dir, owner: 'app', now: now);
    final home = HaleyJobQueue(dir, owner: 'home', now: now);
    Future<JobRecord> seen(String id) async =>
        (await home.view()).singleWhere((job) => job.id == id);

    await app.submit(id: 'a', kind: 'picture');
    await home.submit(id: 'b', kind: 'picture');
    await app.claim('a');
    expect((await seen('a')).progress, isNull);
    expect(await app.reportProgress('a', const JobProgress(0, 0, 'Loading')), isTrue);
    expect((await seen('a')).progress!.total, 0);
    expect((await seen('b')).progress, isNull);
    expect(await home.reportProgress('a', const JobProgress(9, 12, 'Wrong owner')), isFalse);
    expect(await app.reportProgress('a', const JobProgress(13, 12, 'Invalid')), isFalse);
    await app.reportProgress('a', const JobProgress(0, 12, 'Sampling'));
    expect((await seen('a')).progress!.done, 0);
    expect((await seen('a')).progress!.total, 12);
    await app.reportProgress('a', const JobProgress(12, 12, 'Sampling'));
    expect((await seen('a')).state, JobState.running);
    await app.reportProgress('a', const JobProgress(0, 0, 'Decoding'));
    expect((await seen('a')).progress!.stage, 'Decoding');
    await app.finish('a', JobState.done, result: {'kind': 'picture', 'id': 'image1'});
    await home.claim('b');
    await home.reportProgress('b', const JobProgress(0, 12, 'Sampling'));
    expect(await app.reportProgress('a', const JobProgress(12, 12, 'Old event')), isFalse);
    expect((await seen('a')).progress, isNull);
    expect((await seen('b')).progress!.done, 0);
    expect((await seen('b')).progress!.total, 12);
    expect((await seen('b')).state, JobState.running);
    await app.cancel('b');
    expect(await home.reportProgress('b', const JobProgress(1, 12, 'Late update')), isFalse);
  });

  test('two runners working at once never overlap and keep the order', () async {
    final engines = [HaleyJobQueue(dir, owner: 'app'), HaleyJobQueue(dir, owner: 'home')];
    var inside = 0, most = 0;
    final started = <String>[];
    for (var i = 0; i < 6; i++) {
      await engines[i % 2].submit(id: 'j$i', kind: 'picture');
    }
    Future<void> run(HaleyJobQueue q, String id) async {
      final j = await q.waitTurn(id, poll: const Duration(milliseconds: 3));
      expect(j!.state, JobState.running);
      inside++;
      most = most < inside ? inside : most;
      started.add(id);
      await Future<void>.delayed(const Duration(milliseconds: 15));
      inside--;
      await q.finish(id, JobState.done);
      await q.releaseMaker(id);
    }

    await Future.wait([for (var i = 5; i >= 0; i--) run(engines[i % 2], 'j$i')]);
    expect(most, 1);
    expect(started, ['j0', 'j1', 'j2', 'j3', 'j4', 'j5']);
  });

  test('a cancel from the other screen: waiting never starts, running is asked to stop', () async {
    final app = HaleyJobQueue(dir, owner: 'app', now: now);
    final home = HaleyJobQueue(dir, owner: 'home', now: now);
    await home.submit(id: 'h1', kind: 'song');
    await home.submit(id: 'h2', kind: 'picture');
    expect((await home.claim('h1'))!.state, JobState.running);

    final c = await app.cancel('h2');
    expect(c!.state, JobState.cancelled);
    expect(c.note, 'Cancelled before it started.');
    await home.finish('h1', JobState.done);
    expect((await home.claim('h2'))!.state, JobState.cancelled, reason: 'it never starts');

    await home.submit(id: 'h3', kind: 'song');
    expect((await home.claim('h3'))!.state, JobState.running);
    expect(await home.heartbeat(), isEmpty);
    expect((await app.cancel('h3'))!.stopAsked, isTrue);
    expect((await app.view()).firstWhere((j) => j.id == 'h3').state, JobState.running,
        reason: 'a stop request is not an ending');
    expect(await home.heartbeat(), {'h3'});
    await home.finish('h3', JobState.stopped, note: 'Stopped.');
    expect((await app.view()).firstWhere((j) => j.id == 'h3').state, JobState.stopped);
    expect(await app.cancel('nope'), isNull);
  });

  test('a restart in the middle: a live peer is left alone, a gone one is settled', () async {
    final home = HaleyJobQueue(dir, owner: 'home', now: now);
    await home.submit(id: 'h1', kind: 'song');
    await home.submit(id: 'h2', kind: 'picture');
    await home.claim('h1');

    // The app restarts while Home is still working: it shows Home's jobs as they are.
    var app = HaleyJobQueue(dir, owner: 'app-1', now: now);
    await app.submit(id: 'a1', kind: 'picture');
    var seen = {for (final j in await app.view()) j.id: j.state};
    expect(seen, {'h1': JobState.running, 'h2': JobState.queued, 'a1': JobState.queued});
    expect((await app.claim('a1'))!.state, JobState.queued);

    // Home dies (no more lease renewals). Past its lease, its work is settled once.
    clock += const Duration(seconds: 31).inMilliseconds;
    app = HaleyJobQueue(dir, owner: 'app-2', now: now);
    await app.submit(id: 'a2', kind: 'song');
    seen = {for (final j in await app.view()) j.id: j.state};
    expect(seen['h1'], JobState.uncertain);
    expect(seen['h2'], JobState.cancelled);
    expect(seen['a1'], JobState.cancelled, reason: 'app-1 is gone too');
    expect((await app.claim('a2'))!.state, JobState.running, reason: 'the model slot is free again');
    expect((await app.view()).firstWhere((j) => j.id == 'h1').note, 'Haley was closed while this was running.');

    // Home comes back and reports the real ending of the job it had: that is kept.
    await home.finish('h1', JobState.done, result: {'kind': 'audio', 'id': 's-9'});
    final h1 = (await app.view()).firstWhere((j) => j.id == 'h1');
    expect(h1.state, JobState.done);
    expect(h1.result!['id'], 's-9');
  });

  test('changes from two isolates at once are never lost', () async {
    final path = dir.path;
    Future<void> burst(String name) => Isolate.run(() async {
          final q = HaleyJobQueue(Directory(path), owner: name);
          await Future.wait([for (var i = 0; i < 25; i++) q.submit(id: '$name-$i', kind: 'sound')]);
        });
    await Future.wait([burst('app'), burst('home')]);
    final all = await HaleyJobQueue(dir, owner: 'reader').view();
    expect(all.length, 50);
    expect(all.map((j) => j.seq).toSet().length, 50, reason: 'every job has its own place in line');
  });

  test('damaged state is refused and its bytes are preserved', () async {
    final file = File('${dir.path}/jobs.json')..writeAsStringSync('{not json');
    final q = HaleyJobQueue(dir, owner: 'app', now: now);
    await expectLater(q.view(), throwsFormatException);
    await expectLater(q.submit(id: 'x', kind: 'picture'), throwsFormatException);
    expect(file.readAsStringSync(), '{not json');
  });

  test('expired heartbeat cannot release a live maker fence', () async {
    final a = HaleyJobQueue(dir, owner: 'a', now: now);
    final b = HaleyJobQueue(dir, owner: 'b', now: now);
    await a.submit(id: 'a1', kind: 'picture');
    expect((await a.claim('a1', fence: true))?.state, JobState.running);
    clock += const Duration(minutes: 1).inMilliseconds;
    await b.submit(id: 'b1', kind: 'sound');
    expect((await b.claim('b1', fence: true))?.state, JobState.queued);
    expect((await b.view()).firstWhere((j) => j.id == 'a1').state, JobState.running);
    await a.finish('a1', JobState.done, result: {'kind': 'picture', 'id': 'p1'});
    expect((await b.claim('b1', fence: true))?.state, JobState.queued);
    await a.releaseMaker('a1');
    expect((await b.claim('b1', fence: true))?.state, JobState.running);
    await b.releaseMaker('b1');
  });

  test('a screen can watch the queue without changing it', () async {
    final app = HaleyJobQueue(dir, owner: 'app', now: now);
    await app.submit(id: 'a1', kind: 'picture');
    final before = File('${dir.path}/jobs.json').readAsStringSync();
    final first = await HaleyJobQueue(dir, owner: 'screen', now: now).watch().first;
    expect(first.single.id, 'a1');
    expect(File('${dir.path}/jobs.json').readAsStringSync(), before);
  });
}