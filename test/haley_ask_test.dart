// Step B of the one path (one-turn design): every way in hands over one request with
// its own id and its true source, and what answers it is what answered it before.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_intercepts.dart';
import 'package:private_agent/services/haley_model_manager.dart';
import 'package:private_agent/services/haley_pipeline.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/learned_workflows.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Accounts extends HaleyAccountRoute {
  final asked = <(String, String?)>[];
  @override
  bool wants(String said) => said.contains('mailbox fixture');
  @override
  bool whole(String said) => false;
  @override
  bool asksFirst(String said) => false;
  @override
  bool touches(String said) => wants(said);
  @override
  Future<HaleyTurnResult?> answer(String said, {bool withoutScreen = false}) async {
    asked.add((said, HaleyAsk.current?.words));
    return const HaleyTurnResult('Read.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final taken = <HaleyAsk>[];
  final ran = <(String, HaleyAsk?)>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    taken.clear();
    ran.clear();
    HaleyAsk.onTaken = taken.add;
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/local_voice'), (_) async => true);
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (_) async => 1);
    HaleyRuns.instance.resetForTest();
    HaleyRuns.jobs = () async => null;
    HaleyIntercepts.instance = HaleyIntercepts(
      models: HaleyModelManager(memory: () async => const MemoryInfo(availableBytes: 8 << 30, lowMemory: false)),
      workflows: LearnedWorkflows(approvedNames: () => const []),
      pipeline: HaleyPipelineVoice(saved: () => {}, modelAction: (o, t, p) async => ''),
      runWorkflow: (_) async => '',
      extra: [
        (
          wants: (text) => text.contains('orchard'),
          answerer: TurnAnswerer('fixture', (text) async {
            ran.add((text, HaleyAsk.current));
            return const HaleyTurnResult('Done.');
          }),
        ),
      ],
    );
  });

  tearDown(() {
    HaleyAsk.onTaken = null;
    HaleyIntercepts.instance = null;
    HaleyAccountRoute.instance = HaleyAccountRoute();
    HaleyRuns.instance.resetForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  Future<Object?> card(Object said) async {
    const codec = StandardMethodCodec();
    Object? back;
    await binding.defaultBinaryMessenger.handlePlatformMessage('com.local.haley/headless_turn',
        codec.encodeMethodCall(MethodCall('turn', said)), (data) => back = data == null ? null : codec.decodeEnvelope(data));
    return back;
  }

  test('her screen: one request, its step knows it, and the work runs once', () async {
    await JarvisService.instance.processCommand('open the orchard', origin: JarvisTurnOrigin.ownerTyped);
    expect(ran, hasLength(1));
    expect(taken.first.source, AskSource.ownerTyped);
    expect(taken.first.surface, AskSurface.screen);
    expect(ran.single.$2!.parent, taken.first.id);
  });

  test('a queue: each step is its own request under the one that was asked', () async {
    await JarvisService.instance.processCommand('set a timer for the orchard, then play the orchard song', origin: JarvisTurnOrigin.ownerTyped);
    expect(ran, hasLength(2));
    expect({for (final r in ran) r.$2!.parent}, {taken.first.id});
    expect({for (final r in ran) r.$2!.id}, hasLength(2));
  });

  test('a suggestion is named a tap, and still gets only what it got before', () async {
    await JarvisService.instance
        .processCommand('yes', surface: AskSurface.suggestion, source: AskSource.ownerTap)
        .timeout(const Duration(seconds: 5), onTimeout: () {});
    expect(taken.first.source, AskSource.ownerTap);
    expect(taken.first.surface, AskSurface.suggestion);
    expect(ran, isEmpty);
  });

  test('an account request mixed with another: both are parts of the one request', () async {
    final accounts = HaleyAccountRoute.instance = _Accounts();
    await JarvisService.instance.processCommand('read the mailbox fixture, then open the orchard', origin: JarvisTurnOrigin.ownerTyped)
        .timeout(const Duration(seconds: 5), onTimeout: () {});
    expect(accounts.asked.first.$1, accounts.asked.first.$2, reason: 'the account part is its own request');
    expect(taken.skip(1), isNotEmpty);
    expect(taken.skip(1).every((a) => a.parent != null), isTrue);
    expect(ran, hasLength(1));
  });

  test('the card: spoken, typed and a button keep their source; locked is kept and nothing runs', () async {
    const port = MethodChannel('com.local.haley/headless_turn');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(port, (_) async => null);
    HaleyHeadlessTurn.serve();
    HaleyHeadlessTurn.cardUnlocked = true;
    for (final (given, source) in [
      ('open the orchard', AskSource.ownerVoice),
      ({'words': 'open the orchard', 'by': 'ownerTyped'}, AskSource.ownerTyped),
      ({'words': 'open the orchard', 'by': 'ownerTap'}, AskSource.ownerTap),
    ]) {
      taken.clear();
      expect(await card(given), isA<Map>());
      expect(taken.first.source, source);
      expect(taken.first.surface, AskSurface.card);
    }
    taken.clear();
    HaleyHeadlessTurn.cardUnlocked = false;
    expect(((await card({'words': 'open the orchard', 'by': 'ownerTyped'})) as Map)['handled'], false);
    expect(taken, isEmpty);
    HaleyHeadlessTurn.cardUnlocked = true;
  });

  test('native card answer fallback gets an intake ID before asking its model', () async {
    const port = MethodChannel('com.local.haley/headless_turn');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(port, (call) async {
      expect(call.method, 'ready');
      return null;
    });
    addTearDown(() => binding.defaultBinaryMessenger.setMockMethodCallHandler(port, null));
    HaleyHeadlessTurn.serve();
    HaleyHeadlessTurn.cardUnlocked = true;
    final previous = HaleyHeadlessTurn.answerForTest;
    addTearDown(() {
      HaleyHeadlessTurn.answerForTest = previous;
      HaleyHeadlessTurn.cardUnlocked = true;
    });
    final writing = <HaleyAsk>[];
    HaleyHeadlessTurn.answerForTest = (words) async {
      writing.add(HaleyAsk.current!);
      return 'Rainbows bend light.';
    };

    Future<Object?> nativeAnswer([Object given = 'Tell me about rainbows', String method = 'answer']) async {
      const codec = StandardMethodCodec();
      Object? back;
      await binding.defaultBinaryMessenger.handlePlatformMessage(
          'com.local.haley/headless_turn',
          codec.encodeMethodCall(MethodCall(method, given)),
          (data) => back = data == null ? null : codec.decodeEnvelope(data));
      return back;
    }

    expect(await nativeAnswer(), 'Rainbows bend light.');
    expect(await nativeAnswer(), 'Rainbows bend light.');
    expect(writing.map((ask) => ask.surface), everyElement(AskSurface.card));
    expect(writing.map((ask) => ask.source), everyElement(AskSource.ownerVoice));
    expect(writing.map((ask) => ask.turnId).toSet(), hasLength(2));

    const turnId = 'fe19d541c2b446ef8a2c7fe303e34001';
    final typed = {'words': 'Tell me about rainbows', 'by': 'ownerTyped', 'turnId': turnId};
    await card({...typed, 'words': 'open the orchard'});
    expect(taken.last.rootTurnId, turnId);
    expect(await nativeAnswer(typed), 'Rainbows bend light.');
    expect(await nativeAnswer(typed), 'Rainbows bend light.');
    final retries = writing.skip(2);
    expect(retries.map((a) => a.turnId), everyElement(turnId));
    expect(retries.map((a) => a.source), everyElement(AskSource.ownerTyped));
    expect(retries.last.step('a step').rootTurnId, turnId);
    await nativeAnswer({...typed, 'turnId': 'this is not an opaque intake ID'});
    expect(writing.last.turnId, matches(r'^[0-9a-f]{32}$'));
    expect(writing.last.turnId, isNot(turnId));
    HaleyHeadlessTurn.cardUnlocked = false;
    expect(await nativeAnswer(typed), isNull);
    expect(writing, hasLength(5));

    // Open again, then close the native session while a valid result is pending.
    HaleyHeadlessTurn.cardUnlocked = true;
    final started = Completer<void>();
    final finish = Completer<String>();
    HaleyHeadlessTurn.answerForTest = (_) async {
      started.complete();
      return finish.future;
    };
    final late = nativeAnswer(typed);
    await started.future.timeout(const Duration(seconds: 2));
    await nativeAnswer('', 'sessionEnded');
    finish.complete('Late synthetic answer.');
    expect(await late, isNull);
  });

  test('stop is a request of its own, never a step of what went before', () async {
    await JarvisService.instance.processCommand('stop', origin: JarvisTurnOrigin.ownerTyped);
    expect(taken.first.parent, isNull);
    expect(ran, isEmpty);
  });

  test('every way in says who is asking', () {
    final silent = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final text = f.readAsStringSync();
      for (final m in RegExp(r'(?<!Future<void> )\bprocessCommand\(').allMatches(text)) {
        var depth = 1, i = m.end;
        while (depth > 0 && i < text.length) {
          depth += switch (text[i++]) { '(' => 1, ')' => -1, _ => 0 };
        }
        final call = text.substring(m.start, i);
        if (!call.contains('source:') && !call.contains('again:') && !call.contains('JarvisTurnOrigin.')) silent.add('${f.path}: $call');
      }
    }
    expect(silent, isEmpty);
  });
}
