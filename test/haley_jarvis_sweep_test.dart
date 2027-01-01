// What the sweep of the original features found broken (Dec 13), each from where the owner asks.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/air_gesture_service.dart';
import 'package:private_agent/services/calendar_reminder_service.dart';
import 'package:private_agent/services/charging_telemetry_service.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_telegram_desk.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/proactive_agent_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/telegram_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final s = SettingsService.instance;

  void phone(String channel, Future<Object?> Function(MethodCall) answers) {
    messenger.setMockMethodCallHandler(MethodChannel(channel), answers);
    addTearDown(() => messenger.setMockMethodCallHandler(MethodChannel(channel), null));
  }

  Future<void> prefs([Map<String, Object> saved = const {}]) async {
    SharedPreferences.setMockInitialValues(saved);
    await s.init();
    await s.refresh();
  }

  test('air gestures go on and off from the wake card, and the phone does the gesture', () async {
    await prefs();
    var on = false;
    final asked = <String>[];
    phone('haley/air_gestures', (c) async {
      asked.add(c.method);
      if (c.method == 'isOn') return on;
      on = c.method == 'start';
      return true;
    });
    Future<Object?> says(String t) async => (await HaleyHeadlessTurn().run(t))['spoken'];
    expect(await says('turn on air gestures'), 'Air gestures are on.');
    expect(on, isTrue);
    final air = AirGestureService.instance;
    await air.handleNativeCall(const MethodCall('gesture', {'gesture': 'wave', 'did': 'Next track requested'}));
    expect((air.lastGesture, air.statusMessage), ('wave', 'Detected wave: Next track requested'));
    expect(asked, isNot(contains('try')), reason: 'done on the phone side already');
    expect(await says('are air gestures on'), 'Air gestures are on.');
    expect(await says('turn off air gestures'), 'Air gestures are off.');
    expect(on, isFalse);
    expect(await says('what are air gestures'), contains('Wave a hand'));
    expect(on, isFalse, reason: 'a question changes nothing');
  });

  test('a price with Online off offers the internet from the card', () async {
    await prefs();
    final said = '${(await HaleyHeadlessTurn().run('what is the price of Bitcoin'))['spoken']}';
    expect(said.toLowerCase(), contains('internet'));
    expect(said, isNot(contains('unavailable')));
  });

  test("a meeting in the phone's calendar is announced once its reminder is on", () async {
    await prefs();
    await s.setProactiveMeetingReminders(true);
    final now = DateTime.now();
    final at = now.add(const Duration(minutes: 20));
    phone('haley/calendar', (c) async => switch (c.method) {
          'granted' => true,
          'events' => [
              {'title': 'Holiday', 'begin': now.millisecondsSinceEpoch, 'allDay': true, 'where': '', 'id': 1},
              {'title': 'Dentist', 'begin': at.millisecondsSinceEpoch, 'allDay': false, 'where': 'Main Street 4', 'id': 2},
            ],
          _ => null,
        });
    final soon = await CalendarReminderService.instance.soon(now, const Duration(hours: 3));
    expect([for (final e in soon) (e.title, e.location)], [('Dentist', 'Main Street 4')]);
    final due = await ProactiveAgentService.instance.evaluateProactiveNeeds(nowOverride: now);
    expect(due?.spokenPrompt, allOf(contains('Dentist'), contains('Main Street 4')));

    // Not over her card, not again after a restart, else aloud.
    var cardUp = true;
    phone('haley/bubble', (c) async => cardUp);
    final lifecycle = <(String, Object?)>[];
    phone('haley/away', (c) async {
      lifecycle.add((c.method, c.arguments));
      return c.method == 'claimReminder' ? 77 : true;
    });
    final agent = ProactiveAgentService.instance, jarvis = JarvisService.instance;
    await agent.checkAndTriggerProactiveAlert();
    expect(jarvis.isAwaitingProactiveConfirmation, isFalse);
    cardUp = false;
    final p = await SharedPreferences.getInstance();
    await p.setString('haley_proactive_said', '{"${due!.id}":${now.millisecondsSinceEpoch}}');
    await agent.checkAndTriggerProactiveAlert();
    expect(jarvis.isAwaitingProactiveConfirmation, isFalse);
    await agent.clearDeduplicationHistory();
    await agent.checkAndTriggerProactiveAlert();
    expect(p.getString('haley_proactive_said'), contains(due.id));
    expect(lifecycle.map((e) => e.$1), ['claimReminder', 'finishReminder']);
    expect(lifecycle.last.$2, {'ticket': 77, 'attempted': true});
    agent.dismissSuggestion();
  });

  test('a foreground reminder cannot dispatch when the away route already owns it', () async {
    await prefs({'jarvis_auto_speak_enabled': true, 'proactive_battery_alert': true,
      'proactive_voice_confirmation_enabled': false});
    phone('com.privateagent/accessibility', (c) async =>
      c.method == 'getBatteryStatus' ? {'level': 18, 'isCharging': false} : null);
    phone('haley/bubble', (_) async => false);
    final calls = <String>[];
    phone('haley/away', (c) async {
      calls.add(c.method);
      return 0;
    });
    await ProactiveAgentService.instance.checkAndTriggerProactiveAlert();
    expect((await SharedPreferences.getInstance()).getString('haley_proactive_said'), isNull);
    expect(calls, ['claimReminder']);
  });

  test('a claim received after revocation is released without dispatch', () async {
    await prefs({'jarvis_auto_speak_enabled': true, 'proactive_battery_alert': true,
      'proactive_voice_confirmation_enabled': false});
    phone('com.privateagent/accessibility', (c) async =>
      c.method == 'getBatteryStatus' ? {'level': 18, 'isCharging': false} : null);
    phone('haley/bubble', (_) async => false);
    final requested = Completer<void>();
    final claim = Completer<int>();
    final finished = <Object?>[];
    phone('haley/away', (c) async {
      if (c.method == 'claimReminder') {
        requested.complete();
        return claim.future;
      }
      finished.add(c.arguments);
      return true;
    });
    final pending = ProactiveAgentService.instance.checkAndTriggerProactiveAlert();
    await requested.future.timeout(const Duration(seconds: 2));
    await s.setProactiveBatteryAlert(false);
    claim.complete(81);
    await pending;
    expect(finished, [{'ticket': 81, 'attempted': false}]);
    expect((await SharedPreferences.getInstance()).getString('haley_proactive_said'), isNull);
  });

  test('a revoked foreground alert does not speak or consume the reminder', () async {
    await prefs({'jarvis_auto_speak_enabled': true, 'proactive_battery_alert': true,
      'proactive_voice_confirmation_enabled': false});
    phone('com.privateagent/accessibility', (c) async =>
      c.method == 'getBatteryStatus' ? {'level': 18, 'isCharging': false} : null);
    final admitted = Completer<void>();
    final idle = Completer<bool>();
    phone('haley/bubble', (c) {
      admitted.complete();
      return idle.future;
    });
    phone('flutter_tts', (_) async => true);
    final pending = ProactiveAgentService.instance.checkAndTriggerProactiveAlert();
    await admitted.future.timeout(const Duration(seconds: 2));
    await s.setProactiveBatteryAlert(false);
    idle.complete(false);
    await pending;
    final p = await SharedPreferences.getInstance();
    expect(p.getString('haley_proactive_said'), isNull,
        reason: 'a switch revoked before the final dispatch did not deliver a reminder');
  });

  test('Telegram listens again when Online comes back, from here or from the card', () async {
    await prefs({'haley_online_allowed': true, 'telegram_token': 'fixture', 'telegram_enabled': true});
    final t = TelegramService.instance..clientForTest = MockClient((_) async => http.Response('{"result":[]}', 500));
    addTearDown(t.stop);
    t.match();
    expect(t.isRunning, isTrue);
    await s.setOnlineAllowed(false);
    t.match();
    expect(t.isRunning, isFalse);
    await s.setOnlineAllowed(true);
    t.match();
    expect(t.isRunning, isTrue);
    await s.setTelegramEnabled(false);
    t.match();
    expect(t.isRunning, isFalse);
  });

  test('plugging in is silent when "Speak up on her own" is off', () async {
    await prefs();
    final said = <String>[];
    final c = ChargingTelemetryService.instance..say = (w) async => said.add(w);
    const plug = MethodCall('onPowerConnected', {'isCharging': true, 'batteryLevel': 50});
    await s.setJarvisAutoSpeakEnabled(false);
    await c.handleNativeCall(plug);
    expect(said, isEmpty);
    await s.setJarvisAutoSpeakEnabled(true);
    await c.handleNativeCall(plug);
    expect(said, isEmpty, reason: 'its own switch is off until it is turned on');
    await s.setProactiveCharging(true);
    await c.handleNativeCall(plug);
    expect(said.single, startsWith('Power connected.'));
  });

  /// What the phone side (HaleyAway, HaleyHeadless) asks the card's engine.
  Future<Object?> asks(String method, [Object? args]) async {
    const codec = StandardMethodCodec();
    final back = await messenger.handlePlatformMessage(
        'com.local.haley/headless_turn', codec.encodeMethodCall(MethodCall(method, args)), (_) {});
    return back == null ? null : codec.decodeEnvelope(back);
  }

  test('nothing is said unasked on a new install', () async {
    await prefs();
    phone('com.local.haley/headless_turn', (_) async => null);
    HaleyHeadlessTurn.serve();
    expect(await asks('remind', {'locked': false, 'say': true}), isNull);
    expect([s.jarvisAutoSpeakEnabled, s.proactiveCommuteEnabled, s.proactiveNightModePrompt, s.proactiveMorningBriefingPrompt,
      s.proactiveStudyPrompt, s.proactiveTaskReminderPrompt, s.proactiveMeetingReminders, s.proactiveBatteryAlert,
      s.proactiveCharging, s.proactiveGreeting], everyElement(isFalse));
  });

  test('a reminder with her screen closed: said once on the card, and a yes does it', () async {
    await prefs();
    await s.setProactiveMeetingReminders(true);
    final at = DateTime.now().add(const Duration(minutes: 20));
    phone('haley/calendar', (c) async => switch (c.method) {
          'granted' => true,
          'nextBegin' => at.millisecondsSinceEpoch,
          'events' => [{'title': 'Dentist', 'begin': at.millisecondsSinceEpoch, 'allDay': false, 'where': '', 'id': 2}],
          _ => null,
        });
    phone('com.local.haley/headless_turn', (_) async => null);
    HaleyHeadlessTurn.serve();
    // Locked: never what it is.
    final locked = await asks('remind', {'locked': true, 'say': false}) as Map;
    expect(locked['notice'], allOf(startsWith('Something on your calendar starts at'), isNot(contains('Dentist'))));
    expect(locked.containsKey('spoken'), isFalse);
    await asks('unlocked', true);
    final due = await asks('remind', {'locked': false, 'say': true}) as Map;
    expect(due['spoken'], contains('Dentist'));
    expect(due['receipt'], isA<String>());
    // The actual card delivery returns the same receipt; a bare
    // notification ID is not a spoken confirmation.
    await asks('reminded', {'id': due['id'], 'voiceReceipt': due['receipt']});
    expect(await asks('remind', {'locked': false, 'say': true}), isNull, reason: 'told once');
    final yes = await asks('turn', {'words': 'yes', 'by': 'ownerVoice'}) as Map;
    expect((yes['handled'], yes['launch'] == null || yes['words'] == 'Show calendar' || yes['launch'] == 'calendar-app'), (true, true), reason: '$yes');
  });

  test('Telegram is answered by one engine at a time, and not while the phone is locked', () async {
    await prefs({'haley_online_allowed': true, 'telegram_token': 'fixture', 'telegram_enabled': true, 'telegram_owner_chat': '5', 'telegram_owner_checked': '5'});
    final sent = <String>[];
    final t = TelegramService.instance
      ..clientForTest = MockClient((r) async {
        if (r.url.path.endsWith('sendMessage')) sent.add('${(jsonDecode(r.body) as Map)['text']}');
        return http.Response('{"result":[]}', r.url.path.endsWith('getUpdates') ? 500 : 200);
      });
    addTearDown(t.stop);
    var mine = false, open = false;
    phone('haley/away', (c) async => c.method == 'mayPoll' ? mine : open);
    phone('com.privateagent/accessibility', (c) async => c.method == 'isServiceEnabled' ? false : null);
    await t.look();
    expect(t.isRunning, isFalse, reason: 'her screen has it');
    mine = true;
    await t.look();
    expect(t.isRunning, isTrue);
    wireTelegram(card: true);
    Future<void> writes(String chat, String text) async {
      await t.handleUpdate({'update_id': 1, 'message': {'chat': {'id': chat, 'type': 'private'}, 'text': text}});
      await pumpEventQueue(times: 200);
    }
    await writes('5', '/status');
    expect(sent.last, contains('Idle'));
    await writes('5', 'open the calculator');
    expect(sent.last, contains('your phone is locked'));
    await writes('5', 'turn off the wifi');
    expect(sent.last, isNot(contains('your phone is locked')), reason: 'what works by voice on the lock screen works here too');
    open = true;
    await writes('5', 'open the calculator');
    expect(sent.any((m) => m.startsWith('🚀 Starting task: open the calculator')), isTrue);
    final before = sent.length;
    await writes('6', 'open the calculator');
    expect(sent.length, before, reason: 'a chat that is not paired gets nothing');
  });
}
