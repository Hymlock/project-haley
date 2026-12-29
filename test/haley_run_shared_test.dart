import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The queue card's saved history is shared by Haley's screen and the windowless engine.
/// Loading it never settles the other engine's runs while that engine is still there, and
/// saving never writes over them (audit, finding 4).
const _key = 'haley_runs_v1';

Directory _scratch() {
  final base = Platform.environment['HALEY_TEST_TMP'];
  final root = base == null ? Directory.systemTemp : Directory(base);
  root.createSync(recursive: true);
  return root.createTempSync('haley-runs-');
}

Future<void> until(Future<bool> Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 8));
  while (!await ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<List<Map<String, Object?>>> saved() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final raw = prefs.getString(_key);
  return raw == null ? [] : [for (final r in jsonDecode(raw) as List) (r as Map).cast<String, Object?>()];
}

void main() {
  late Directory dir;
  late int clock;
  late HaleyJobQueue home, app;
  late String songJob;
  late Map<String, Object?> homeRun;

  setUp(() async {
    dir = _scratch();
    clock = DateTime.now().millisecondsSinceEpoch;
    home = HaleyJobQueue(dir, owner: 'home', now: () => clock);
    app = HaleyJobQueue(dir, owner: 'app', now: () => clock);
    HaleyRuns.jobs = () async => app;
    HaleyRuns.instance.resetForTest();
    // The Home card's engine is making a song; its run is saved as it wrote it.
    songJob = HaleyJobQueue.newId('j');
    await home.submit(id: songJob, kind: 'song', title: 'Making a song');
    await home.claim(songJob);
    await home.reportProgress(songJob, const JobProgress(2, 5, 'Rendering'));
    homeRun = {
      'id': 1000, 'said': 'sing me a song about rain', 'at': 1000, 'cancelled': false, 'owner': 'home',
      'steps': [
        {'id': 1, 'text': 'sing me a song about rain', 'state': 'running', 'note': '', 'status': 'Running', 'job': songJob, 'progress': {'done': 1, 'total': 5, 'stage': 'Old snapshot'}},
        {'id': 2, 'text': 'make a picture of rain', 'state': 'queued', 'note': '', 'status': 'Queued'},
      ],
    };
    SharedPreferences.setMockInitialValues({_key: jsonEncode([homeRun])});
  });
  tearDown(() {
    HaleyRuns.instance.resetForTest();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Left for the OS.
    }
  });

  test('a live run of the other engine loads as it is, and saving keeps it word for word', () async {
    final runs = HaleyRuns.instance;
    await runs.load();
    final peer = runs.runs.single;
    expect(peer.peer, isTrue);
    expect(peer.steps[0].state, RunState.running, reason: 'not "Haley was closed while this was running"');
    expect(peer.steps[0].done, 2);
    expect(peer.steps[1].state, RunState.queued, reason: 'not "Not started: Haley was closed first"');
    expect(runs.active, isNull, reason: 'its own engine drives it; this one only shows it');
    expect(runs.queue, [peer], reason: 'the queue card shows it, read-only');

    final mine = runs.begin('make a picture of a fox', ['make a picture of a fox'], expected: const Duration(minutes: 2));
    mine.steps.single.state = RunState.running;
    mine.touch();
    await until(() async => (await saved()).length == 2);
    final after = await saved();
    expect(after.firstWhere((r) => r['id'] == 1000), homeRun, reason: 'the other engine\'s record is untouched');
    expect(after.firstWhere((r) => r['id'] == mine.id)['owner'], 'app');
    await until(() => home.alive('app')); // a run going here keeps this engine's lease, written on its own
  });

  test('Cancel and Stop on the other engine\'s rows go through the shared queue', () async {
    final runs = HaleyRuns.instance;
    await runs.load();
    final peer = runs.runs.single;
    expect(peer.stopStep(2), isFalse, reason: 'a row with no shared job cannot be reached from here');
    expect(peer.stopStep(1), isTrue);
    await until(() async => (await home.heartbeat()).contains(songJob));
    expect(peer.steps[0].state, RunState.running, reason: 'its own engine says how it ended');
    // That engine stops the song and records it; the next load shows it.
    await home.finish(songJob, JobState.stopped, note: 'Stopped. No result was confirmed.');
    final ended = Map<String, Object?>.from(homeRun)
      ..['steps'] = [
        {...(homeRun['steps'] as List)[0] as Map, 'state': 'cancelled', 'note': 'Stopped. Nothing was kept from this one.'},
        {...(homeRun['steps'] as List)[1] as Map, 'state': 'cancelled', 'note': 'Cancelled before it started.'},
      ];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode([ended]));
    await runs.load();
    expect(runs.runs.single.over, isTrue);
    expect(runs.runs.single.steps[0].note, 'Stopped. No result was confirmed.');
  });

  test('once the other engine is gone, its unfinished rows are settled, never replayed', () async {
    clock += const Duration(seconds: 31).inMilliseconds; // Home stopped renewing its lease.
    await HaleyRuns.instance.load();
    final run = HaleyRuns.instance.runs.single;
    expect(run.peer, isFalse);
    expect(run.steps[0].state, RunState.uncertain);
    expect(run.steps[0].note, 'Haley was closed while this was running.');
    expect(run.steps[1].state, RunState.cancelled);
    expect(run.steps[1].note, 'Not started: Haley was closed first.');
  });

  test('without app storage the history is kept as before', () async {
    HaleyRuns.jobs = () async => null;
    await HaleyRuns.instance.load();
    expect(HaleyRuns.instance.runs.single.steps[0].state, RunState.uncertain);
  });
}