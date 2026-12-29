import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// #1077 item 2: a picture, sound or song spoken to Haley inside the app is a job on the one
// shared queue, like typed in the app and spoken on the wake panel. One job record per
// request (never a second), the run's step follows that job, and the HaleyRuns card rule
// (HaleyRuns.cardAfter, several steps, overlap) decides when the card shows.
Future<void> until(bool Function() ok, {Duration limit = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(limit);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('spoken picture and sound in the app: one shared job each, the run follows it, the 30 s rule', () async {
    // Learned times: a sound takes 4 s here, a picture keeps its first guess (110 s).
    SharedPreferences.setMockInitialValues({'haley_step_seconds_v1': '{"sound": 4}'});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final base = Platform.environment['HALEY_TEST_TMP'];
    final root = base == null ? Directory.systemTemp : Directory(base);
    root.createSync(recursive: true);
    final dir = root.createTempSync('haley-app-jobs-');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Left for the OS.
      }
    });
    final queue = HaleyJobQueue(dir, owner: 'app');
    HaleyJobQueue.sharedForTest = queue;
    addTearDown(() => HaleyJobQueue.sharedForTest = null);
    HaleyRuns.jobs = () async => queue;
    final runs = HaleyRuns.instance..resetForTest();
    await runs.loadTimes();

    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const wake = MethodChannel('com.local.haley/jarvis_wake');
    const voice = MethodChannel('com.local.haley/local_voice');
    const codec = StandardMethodCodec();
    Future<void> incoming(String name, [Object? args]) => messenger.handlePlatformMessage(
          wake.name, codec.encodeMethodCall(MethodCall(name, args)), (_) {});
    Future<void> say(String text) => incoming('event', {'transcript': text});

    var replies = 0;
    final spoken = <String>[];
    messenger.setMockMethodCallHandler(wake, (call) async => true);
    for (final name in ['flutter_tts', 'com.privateagent/speech', 'haley/bubble']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (call) async => true);
    }
    messenger.setMockMethodCallHandler(voice, (call) async {
      if (call.method == 'wakeStatus') return {'label': 'Hello Juniper'};
      if (call.method == 'speakTracked') {
        spoken.add(call.arguments as String);
        final id = 'reply-${++replies}';
        Future.microtask(() async {
          await incoming('event', {'playbackRequested': id});
          await incoming('event', {'spoken': id});
        });
        return id;
      }
      return true;
    });
    final pictureMade = Completer<Object?>();
    final pictureAsks = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/generated_images'), (call) async {
      switch (call.method) {
        case 'available':
          return true;
        case 'generate':
          pictureAsks.add(call.arguments as Map<Object?, Object?>);
          return pictureMade.future;
      }
      return null;
    });
    final soundMade = Completer<Object?>();
    var soundAsks = 0;
    messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/generated_audio'), (call) async {
      switch (call.method) {
        case 'available':
          return true;
        case 'generate':
          soundAsks++;
          return soundMade.future;
      }
      return null;
    });

    final jarvis = JarvisService.instance;
    await jarvis.attachWakeTransport();
    await incoming('wake');

    // A picture: on the queue at once, the step follows that very job.
    unawaited(say('generate me a picture of a red fox'));
    await until(() => spoken.any((s) => s.startsWith('Making your picture now')));
    var jobs = await queue.view();
    expect(jobs, hasLength(1));
    final picture = jobs.single;
    expect(picture.kind, 'picture');
    await until(() => runs.runs.isNotEmpty && runs.runs.first.steps.single.job == picture.id);
    final pictureRun = runs.runs.first;
    expect(pictureRun.shown, isTrue, reason: 'a picture is expected to take more than 30 s');
    await until(() => pictureAsks.isNotEmpty);
    expect(pictureAsks.single['jobId'], picture.id, reason: 'the maker works on the queued job');
    pictureMade.complete({'id': 'p1', 'version': 'v1'});
    await until(() => pictureRun.over);
    expect(pictureRun.steps.single.state, RunState.done);
    expect(pictureRun.steps.single.result?['job'], picture.id);
    jobs = await queue.view();
    expect(jobs.map((j) => j.id), [picture.id], reason: 'one job, never a second');
    expect(jobs.single.state, JobState.done);
    expect(pictureAsks, hasLength(1), reason: 'made once');

    // A sound expected to take 4 s: on the queue, but no card before the 30 s rule says so.
    unawaited(say('make a sound of rain for 5 seconds'));
    await until(() => spoken.any((s) => s.startsWith('Making that sound now')));
    jobs = await queue.view();
    final sound = jobs.singleWhere((j) => j.kind == 'sound');
    await until(() => runs.runs.first.steps.single.job == sound.id);
    final soundRun = runs.runs.first;
    expect(soundRun.shown, isFalse, reason: 'expected 4 s: the card waits for HaleyRuns.cardAfter');
    await until(() => soundAsks == 1);
    soundMade.complete(null);
    await until(() => soundRun.over);
    jobs = await queue.view();
    expect(jobs.where((j) => j.kind == 'sound').map((j) => j.id), [sound.id], reason: 'one sound job');
    expect(jobs.every((j) => j.state.over), isTrue);
    expect(soundAsks, 1);
  });
}
