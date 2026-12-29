import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_document_tools.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_file_actions.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_job_queue.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final api = HaleyFileActions.instance.files.channel;
  final names = HaleyNameMatch.instance;
  setUp(() async {
    HaleyRuns.instance.resetForTest();
    HaleyJobQueue.sharedForTest = HaleyJobQueue(await Directory.systemTemp.createTemp('haley-private-choice-'));
    SharedPreferences.setMockInitialValues({});
    HaleyDocumentTools.endSession();
    names.clear();
  });
  tearDown(() {
    HaleyRuns.instance.resetForTest();
    HaleyJobQueue.sharedForTest = null;
    names.clear();
    HaleyDocumentTools.endSession();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(api, null);
  });

  const exactRequest = FileRequest('openPicker', 'report.pdf', named: true, exactName: true);

  test('exact named fallback never launches the lone substring hit', () async {
    final methods = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(api, (call) async {
      methods.add(call.method);
      return [{'name': 'old-report.pdf', 'path': 'Download/old-report.pdf'}];
    });
    final reply = await answerSharedFile(exactRequest, withoutScreen: false);
    expect(reply.spoken, contains('report.pdf'));
    expect(methods, isNot(contains('open')));
  });

  test('exact named fallback opens one chooser, or none after turn replacement', () async {
    for (final replace in [false, true]) {
      final started = Completer<void>(), release = Completer<void>();
      var active = true;
      final methods = <String>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(api, (call) async {
        methods.add(call.method);
        if (call.method == 'search') {
          started.complete();
          await release.future;
          return [{'name': 'report.pdf', 'path': 'Download/report.pdf'}];
        }
        expect(call.method, 'open');
        expect((call.arguments as Map)['path'], 'Download/report.pdf');
        return 'Requested Android chooser';
      });
      final pending = answerSharedFile(exactRequest, withoutScreen: false, stillActive: () => active);
      await Future.any<void>([started.future, pending.then((_) { fail('Lookup was not exercised'); })]);
      active = !replace;
      release.complete();
      final answer = await pending;
      expect(methods, replace ? ['search'] : ['search', 'open']);
      expect(answer.spoken, contains(replace ? 'expired' : 'I handed report.pdf to Android'));
    }
  });

  test('late close filename match does not create a question after dismissal', () async {
    final started = Completer<void>(), release = Completer<void>();
    final methods = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(api, (call) async {
      methods.add(call.method);
      expect(call.method, 'search');
      final query = (call.arguments as Map)['query'];
      if (query == 'report.pdf') return <Object>[];
      started.complete();
      await release.future;
      return [{'name': 'report.txt', 'path': 'Download/report.txt'}];
    });
    final pending = HaleyDocumentTools.instance.fileRequest(FileRequest.parse('delete report.pdf')!);
    await Future.any<void>([started.future, pending.then((result) { fail('Lookup never reached the slow match: ${result.note}'); })]);
    HaleyDocumentTools.endSession();
    release.complete();
    expect((await pending).note, 'The file request expired.');
    expect(names.choices, isEmpty);
    expect(methods, ['search', 'search']);
  });

  test('late same-name hits do not reveal folders after dismissal', () async {
    final started = Completer<void>(), release = Completer<void>();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(api, (call) async {
      expect(call.method, 'search');
      started.complete();
      await release.future;
      return [
        {'name': 'report.pdf', 'path': 'Download/PrivateA/report.pdf'},
        {'name': 'report.pdf', 'path': 'Download/PrivateB/report.pdf'},
      ];
    });
    final pending = HaleyDocumentTools.instance.fileRequest(FileRequest.parse('delete report.pdf')!);
    await Future.any<void>([started.future, pending.then((_) { fail('Lookup was not exercised'); })]);
    HaleyDocumentTools.endSession();
    release.complete();
    expect((await pending).note, 'The file request expired.');
    expect(names.choices, isEmpty);
    expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
  });

  test('locked document confirmation never runs a held write', () async {
    var writes = 0;
    HaleyDocumentTools.instance.holdConfirm('Save the synthetic document?',
        always: 'files.save', verbs: {'save'}, run: () async {
      writes++;
      return 'Saved synthetic document.';
    });
    final locked = await runZoned(() => answerSharedDocumentOwner('save it'),
        zoneValues: {HaleyExperience.lockedZoneKey: true});
    expect(locked?.spoken, contains('Unlock'));
    expect(writes, 0);
    final owner = await answerSharedDocumentOwner('yes');
    expect(owner?.spoken, 'Saved synthetic document.');
    expect(writes, 1);
    expect(await answerSharedDocumentOwner('yes'), isNull);
    expect(writes, 1);
    HaleyQuestions.instance.clear();
  });

  test('a file name choice cannot revive a dismissed change', () async {
    final methods = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(api, (call) async {
      methods.add(call.method);
      expect(call.method, 'search');
      final query = (call.arguments as Map)['query'];
      return query == 'report.pdf'
          ? <Object>[] : [{'name': 'report.txt', 'path': 'Download/report.txt'}];
    });
    var active = true;
    await HaleyDocumentTools.instance.fileRequest(FileRequest.parse('delete report.pdf')!,
        stillActive: () => active);
    expect(names.choices, ['report.txt']);
    active = false;
    expect(await names.reply('report.txt'), 'The file request expired.');
    expect(methods, ['search', 'search']);
    expect(HaleyDocumentTools.instance.hasPendingReply, isFalse);
  });
}
