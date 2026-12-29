import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_files.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Production Dart contract through the actual HaleyFiles MethodChannel.
// The Android filesystem, external chooser and physical wake card remain separate.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final files = HaleyFiles();
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  const original = 'Download/Fixture/report.txt';
  const renamed = 'Download/Fixture/final.txt';
  const moved = 'Documents/Fixture/report.txt';
  const archive = 'Download/Fixture/report.zip';
  const ticket = 'Documents/Haley/.trash/fixture-ticket';
  const destination = 'Documents/Fixture/Unpacked';
  const steps = <FileAction>[
    (op: 'rename', path: original, to: renamed),
    (op: 'move', path: original, to: moved),
    (op: 'trash', path: original, to: null),
    (op: 'restore', path: ticket, to: original),
    (op: 'zip', path: original, to: archive),
    (op: 'unzip', path: archive, to: destination),
    (op: 'share', path: original, to: null),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final temp = await Directory.systemTemp.createTemp('haley-b25-boundary-');
    HaleyJobQueue.sharedForTest = HaleyJobQueue(temp);
    calls = [];
    bus.setMockMethodCallHandler(files.channel, (call) async {
      if (call.method == 'progress' || call.method == 'cancel') return null;
      calls.add(call);
      return call.method == 'trash' ? ticket : null;
    });
  });

  tearDown(() {
    bus.setMockMethodCallHandler(files.channel, null);
    HaleyJobQueue.sharedForTest = null;
  });

  for (final step in steps.where((s) => s.op != 'share')) {
    test('${step.op} dispatches the exact selection and destination once', () async {
      final result = await HaleyFileActions(files).run([step]);
      expect(result.kind, FileOutcomeKind.done);
      expect((result.count, result.total), (1, 1));
      expect(calls, hasLength(1));
      expect(calls.single.method, step.op);
      expect(calls.single.arguments['path'], step.path);
      expect(calls.single.arguments['to'], step.to);
      if (HaleyFiles.queued.contains(step.op)) {
        expect(calls.single.arguments['job'], isA<String>());
      }
    });
  }

  test('trash ticket resolves back to its original exact file', () async {
    final action = HaleyFileActions(files);
    expect((await action.run([steps[2]])).kind, FileOutcomeKind.done);
    final restore = await action.resolve(FileRequest.parse('restore report.txt')!);
    expect((restore.path, restore.to), (ticket, original));
    expect((await action.run(await action.prepare(restore))).kind, FileOutcomeKind.done);
    expect(calls.map((call) => call.method), ['trash', 'restore']);
    expect(await HaleyFiles.trashed(), isEmpty);
  });

  test('without approval no write or share-chooser request reaches Android', () async {
    for (final step in steps) {
      await expectLater(files.execute(step.op, step.path, to: step.to), throwsStateError);
    }
    expect(calls, isEmpty);
  });

  test('authority denied at the live boundary never widens or retries', () async {
    bus.setMockMethodCallHandler(files.channel, (call) async {
      calls.add(call);
      throw PlatformException(code: 'LOCKED', message: 'Unlock the phone to use Files.');
    });
    final result = await HaleyFileActions(files).run([steps.first]);
    expect(result.kind, FileOutcomeKind.denied);
    expect(result.count, 0);
    expect(calls.map((call) => call.method), ['rename']);
  });
}
