import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_device_setting.dart';
import 'package:private_agent/pipeline_studio/studio_triggers.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('confirmation saves a fixed battery action and only a verified low event sets it', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final session = StudioSession(prefs: () async => prefs);
    await session.load();
    final triggers = StudioTriggers(session: session, prefs: () async => prefs,
        events: const Stream.empty(), ask: (_) async => true, unlocked: () async => true);
    await triggers.load();
    StudioVoice.triggerVoiceForTest = StudioVoice(session, triggers);
    HaleySettingBridge.builtForTest = true;
    await prefs.setBool(HaleySettingBridge.gateKey, true);
    var level = false, readable = true;
    var fingerprint = 'test-one';
    final writes = <String>[];
    Future<({bool sent, String? out})> send(String cmd) async {
      switch (cmd) {
        case 'getprop ro.build.fingerprint':
          return (sent: true, out: fingerprint);
        case 'settings get global low_power':
          return (sent: true, out: readable ? (level ? '1' : '0') : null);
        case 'cmd power set-mode 1':
          writes.add(cmd);
          level = true;
          return (sent: true, out: '');
        default:
          throw StateError('Unexpected command: $cmd');
      }
    }
    final routes = HaleySettingRoutes(send: send)..settle = Duration.zero;
    StudioDeviceSettings.routesForTest = routes;
    addTearDown(() {
      HaleyQuestions.instance.clear();
      HaleySettingBridge.builtForTest = null;
      StudioVoice.triggerVoiceForTest = null;
      StudioDeviceSettings.routesForTest = null;
      triggers.dispose();
      session.dispose();
    });

    const request = 'when my battery is low turn on battery saver';
    await h.card(request, unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(await session.savedWires(), isEmpty);
    await h.card(request);
    expect(h.spoken, contains('below 20 percent'));
    expect(h.spoken, contains('verified as a direct setting'));
    expect(await session.savedWires(), isEmpty);
    await h.card('no');
    expect(await session.savedWires(), isEmpty);
    await h.screen(request);
    await h.screen('yes');
    expect(h.spoken, contains('Saved Battery saver below 20 percent'));
    expect(writes, isEmpty);
    final saved = session.savedTriggers().single;
    expect(saved.kind, StudioTriggerKind.sensor);
    expect(saved.text('stream'), 'battery_pct');
    expect(session.savedWire(saved.workflow), contains('tool.battery_saver_on'));
    expect(session.savedWire(saved.workflow), isNot(contains('tool.jarvis')));
    expect(await triggers.onEvent({
      'kind': 'sensor', 'when': saved.workflow, 'name': 'battery_pct', 'value': 10,
    }), isEmpty, reason: 'sensor workflows have not been enabled');
    expect(await routes.use('battery_saver', true), SettingSet.done);
    writes.clear();
    level = false;
    expect(await StudioDeviceSettings.apply(StudioDeviceSetting.batterySaver), SettingSet.notSent, reason: 'the setting proof is not a workflow grant');
    expect(await triggers.setOn(StudioTriggerKind.sensor, true), isTrue);
    expect(await triggers.sensor(saved.workflow, 'battery_pct', 25), isEmpty);
    expect(await triggers.sensor(saved.workflow, 'battery_pct', 10), [saved.workflow]);
    for (var i = 0; writes.isEmpty && i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(level, true);
    expect(writes, ['cmd power set-mode 1']);

    writes.clear();
    readable = false;
    await session.runSavedQuietly(saved.workflow, 'test readout', still: () => true, mayAct: () async => true);
    expect(writes, isEmpty, reason: 'no setting write without a readable starting state');
    readable = true;
    fingerprint = 'test-two';
    StudioDeviceSettings.routesForTest = HaleySettingRoutes(send: send)..settle = Duration.zero;
    await session.runSavedQuietly(saved.workflow, 'test readout', still: () => true, mayAct: () async => true);
    expect(session.status, contains('verified direct setting route'));
    expect(writes, isEmpty);

    fingerprint = 'test-one';
    StudioDeviceSettings.routesForTest = HaleySettingRoutes(send: send)..settle = Duration.zero;
    expect(await session.addStepToSaved(saved.workflow, 'in.text', {'text': 'Changed after approval'}), isTrue);
    await session.runSavedQuietly(saved.workflow, 'test readout', still: () => true, mayAct: () async => true);
    expect(session.status, contains('no current Battery Saver approval'));
    expect(writes, isEmpty, reason: 'a changed graph cannot reuse the approval');
  });

  test('only a narrow supported trigger can be saved and ranges are bounded', () {
    expect(StudioVoice.triggerRequest('when my battery falls below 25 percent turn on battery saver')?.group(3), isNotNull);
    expect(StudioVoice.triggerRequest('when my battery falls below 300 percent turn on battery saver'), isNull);
    expect(StudioVoice.triggerRequest('when I get home turn on wifi')?.group(1), isNotNull);
    expect(StudioVoice.triggerRequest('when my battery is low text Sam'), isNull);
  });
}
