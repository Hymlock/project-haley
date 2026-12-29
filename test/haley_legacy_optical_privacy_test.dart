import 'dart:async';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_experience.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/haley_screen_only.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/vision_perception_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const screen = MethodChannel('com.privateagent/accessibility');
  const chat = MethodChannel('com.local.haley/embedded_chat');
  const vision = MethodChannel('com.local.haley/vision');
  var networkRequests = 0;
  final noNetwork = MockClient((request) async {
    networkRequests++;
    throw StateError('Unexpected network request');
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await SettingsService.instance.init();
    await SettingsService.instance.setOnlineAllowed(true);
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    for (final channel in [screen, chat, vision]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test('a plain screen look is not permission to reopen a URL', () {
    for (final text in [
      'what is on my screen',
      'summarize what I am looking at',
      'what’s on this screen?',
    ]) {
      expect(HaleyScreenOnly.wantsScreenSummary(text), isTrue, reason: text);
      expect(HaleyScreenOnly.wantsVisibleScreenSummary(text), isTrue, reason: text);
    }
    expect(HaleyScreenOnly.wantsVisibleScreenSummary('summarize this article'), isFalse);
    expect(HaleyScreenOnly.wantsScreenSummary('summarize this article'), isTrue);
    expect(HaleyScreenOnly.wantsVisibleScreenSummary("What's on this page?"), isTrue);
    expect(HaleyScreenOnly.wantsVisibleScreenSummary("what's on this page of history?"), isFalse);
    expect(HaleyScreenOnly.wantsVisibleScreenSummary("what's this page about?"), isFalse);
    expect(HaleyScreenOnly.wantsScreenSummary("what's this page about?"), isTrue);
    expect(HaleyScreenOnly.wantsScreenSummary('write "what is on my screen"'), isFalse);
  });

  test('the inherited screen look sends no URL, password, or dump online', () async {
    var read = 0;
    var live = true;
    messenger.setMockMethodCallHandler(screen, (call) async {
      if (call.method == 'isServiceEnabled') return true;
      if (call.method != 'screenHelp') return null;
      read++;
      return {'status': 'ok', 'window': 'window:fixture',
        'text': 'example.com/synthetic-article\nThe fixture panel describes small garden birds.'};
    });
    messenger.setMockMethodCallHandler(chat, (call) async {
      if (call.method != 'chat') return null;
      expect(call.arguments.toString(), contains('small garden birds'));
      expect(call.arguments.toString(), isNot(contains('password-sentinel')));
      return 'The screen shows a guide to garden birds.';
    });
    final before = networkRequests;
    final result = await http.runWithClient(() async {
      final first = await ProactiveAgentService.instance.analyzeCurrentScreen(active: () => live);
      live = false;
      expect(await ProactiveAgentService.instance.analyzeCurrentScreen(active: () => live), isNull);
      return first;
    }, () => noNetwork);
    expect(result, 'The screen shows a guide to garden birds.');
    expect(read, 2);
    expect(networkRequests, before);
  });

  test('app and wake refuse a secure or disabled screen without reading its text', () async {
    final h = await HaleyBothWays.start(TestWidgetsFlutterBinding.instance, standIn: false);
    const prefix = 'com.privateagent/accessibility.';
    var enabled = false, legacyReads = 0, safeReads = 0, models = 0;
    h.answers['${prefix}isServiceEnabled'] = (_) => enabled;
    h.answers['${prefix}screenHelp'] = (args) {
      expect((args as Map)['readText'], true);
      safeReads++;
      return {'status': 'secure'};
    };
    h.answers['${prefix}dumpScreen'] = (_) {
      legacyReads++;
      return [{'text': 'Synthetic hidden window that must not reach the model.'}];
    };
    h.answers['com.local.haley/embedded_chat.chat'] = (_) {
      models++;
      return 'A hidden-window summary.';
    };
    for (final run in [h.screen, h.card]) {
      enabled = false;
      await run("what's on my screen");
      expect(h.spoken, contains('Screen Control'));
      expect(h.spoken, contains('Permissions'));
      enabled = true;
      await run("what's on my screen");
      expect(h.spoken, contains('screen is private'));
    }
    expect((safeReads, legacyReads, models), (2, 0, 0));
  });

  test('app and wake discard a summary if the visible window or text changes', () async {
    final h = await HaleyBothWays.start(TestWidgetsFlutterBinding.instance, standIn: false);
    var window = '1:fixture', text = 'First test window';
    var switchWindow = false, reads = 0, localCalls = 0;
    h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
      reads++;
      return {'status': 'ok', 'window': window, 'text': text};
    };
    h.answers['com.local.haley/embedded_chat.chat'] = (_) {
      localCalls++;
      if (switchWindow) {
        window = '2:fixture'; // even identical text in a different window is stale
      } else {
        text = 'The same window now has different visible words';
      }
      return 'A private late fixture summary.';
    };
    final before = networkRequests;
    await http.runWithClient(() async {
      for (final run in [h.screen, h.card]) {
        for (final differentWindow in [true, false]) {
          window = '1:fixture';
          text = 'First test window';
          switchWindow = differentWindow;
          await run("what's on my screen");
          expect(h.spoken, contains('Hold the page still'));
          expect(h.spoken, isNot(contains('private late fixture')));
        }
      }
    }, () => noNetwork);
    expect((reads, localCalls, networkRequests - before), (8, 4, 0));
  });

  test('the actual app and wake screen-summary aliases use only visible data', () async {
    final h = await HaleyBothWays.start(TestWidgetsFlutterBinding.instance, standIn: false);
    await SettingsService.instance.setOnlineAllowed(true);
    final before = networkRequests;
    var reads = 0;
    h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
      reads++;
      return {'status': 'ok', 'window': '2:fixture', 'text': 'example.com/visible-fixture\nLocal fixture about a ceramic planter.'};
    };
    h.answers['com.local.haley/embedded_chat.chat'] = (arguments) {
      expect(arguments.toString(), contains('ceramic planter'));
      return 'A ceramic planter is on the screen.';
    };
    await http.runWithClient(() async {
      await h.screen('summarize what I am looking at');
      expect(h.spoken, 'A ceramic planter is on the screen.');
      await h.card("what's on my screen");
      expect(h.spoken, 'A ceramic planter is on the screen.');
      expect(h.result['privateRead'], true);
    }, () => noNetwork);
    expect(reads, 4);
    expect(networkRequests, before);
  });

  for (final wake in [false, true]) {
    test('the current-page question reads only the visible screen (wake: $wake)', () async {
      final h = await HaleyBothWays.start(TestWidgetsFlutterBinding.instance, standIn: false);
      await SettingsService.instance.setOnlineAllowed(true);
      final before = networkRequests;
      var reads = 0;
      h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
        reads++;
        return {'status': 'ok', 'window': '3:fixture', 'text': 'example.com/visible-page-fixture\nOn-screen fixture: ceramic telescope.'};
      };
      h.answers['com.local.haley/embedded_chat.chat'] = (arguments) {
        expect(arguments.toString(), contains('ceramic telescope'));
        expect(arguments.toString(), isNot(contains('synthetic-page-password')));
        return 'The page shows a ceramic telescope.';
      };
      const words = "What's on this page?";
      Future<void> earlier() => HaleyOpenTurn.write(
          request: 'An earlier synthetic request', reply: 'Which one?', by: HaleyOpenTurn.card);
      await http.runWithClient(() async {
        if (wake) {
          await h.card(words, before: earlier, dispatchFromHome: true);
        } else {
          await h.screen(words, before: earlier);
        }
        expect(reads, 2, reason: 'the exact request must read the visible page');
        expect(h.spoken, 'The page shows a ceramic telescope.');
        expect(await HaleyOpenTurn.read(), isNull);
        if (wake) {
          expect(h.result['privateRead'], true);
          await h.card(words, unlocked: false, dispatchFromHome: true);
          expect(h.spoken, contains('Unlock'));
          expect(reads, 2);
        }
      }, () => noNetwork);
      expect(networkRequests, before);
    });
  }

  test('a compound current-screen question cannot save visible words in task history', () async {
    final h = await HaleyBothWays.start(TestWidgetsFlutterBinding.instance, standIn: false);
    await SettingsService.instance.setOnlineAllowed(true);
    final prefs = await SharedPreferences.getInstance();
    const marker = 'synthetic-amethyst-screen-words';
    var reads = 0;
    h.answers['com.privateagent/accessibility.screenHelp'] = (_) {
      reads++;
      return {'status': 'ok', 'window': '4:fixture', 'text': marker};
    };
    h.answers['com.local.haley/embedded_chat.chat'] = (_) => 'Private visible text: $marker';
    const words = "brain dump: what's on this page; what time is it";
    for (final wake in [false, true]) {
      HaleyRuns.instance.resetForTest();
      await http.runWithClient(() async {
        if (wake) {
          await h.card(words, fresh: false, dispatchFromHome: true);
        } else {
          await h.screen(words, fresh: false);
        }
      }, () => noNetwork);
      final run = HaleyRuns.instance.runs.firstWhere((row) => row.steps.length == 2);
      for (var i = 0; !run.over && i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(run.toJson().toString(), isNot(contains(marker)));
      expect(reads, 0, reason: 'the queue cannot read this private screen (wake: $wake)');
      expect(run.steps.map((step) => step.state), [RunState.failed, RunState.done]);
      String? saved;
      for (var i = 0; i < 100; i++) {
        await prefs.reload();
        saved = prefs.getString('haley_runs_v1');
        if (saved?.contains('what time is it') == true) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(saved, contains('what time is it'));
      expect(saved, isNot(contains(marker)));
    }
  });

  test('missing local vision does not send a camera photo or invent a result', () async {
    var visionCalls = 0;
    messenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'missing';
      if (call.method == 'describe') visionCalls++;
      return null;
    });
    final before = networkRequests;
    final result = await http.runWithClient(
      () => VisionPerceptionService.instance.inspectOpticalSnapshot(mockBase64: 'AQIDBA=='),
      () => noNetwork,
    );
    expect(result.isSuccess, isFalse);
    expect(result.spokenSummary, contains('Offline vision'));
    expect(visionCalls, 0);
    expect(networkRequests, before);
  });

  test('a lock during the offline visual answer withholds it from UI and speech', () async {
    final started = Completer<void>();
    final answer = Completer<String>();
    var locked = false;
    messenger.setMockMethodCallHandler(vision, (call) async {
      if (call.method == 'available') return 'ok';
      if (call.method != 'describe') return null;
      started.complete();
      return answer.future;
    });
    final service = VisionPerceptionService.instance;
    final reading = runZoned(
      () => service.inspectOpticalSnapshot(mockBase64: 'AQIDBA=='),
      zoneValues: {HaleyExperience.lockedZoneKey: () => locked},
    );
    await started.future.timeout(const Duration(seconds: 3));
    locked = true;
    answer.complete('A stale private answer');
    final result = await reading;
    expect(result.isSuccess, isFalse);
    expect(result.spokenSummary, contains('Unlock'));
    expect(result.spokenSummary, isNot(contains('stale private answer')));
    expect(service.lastResult, isNull);
    expect(service.isInspecting, isFalse);
  });
}