import 'dart:async';
import 'dart:convert';

import 'package:fl_nodes_v2/fl_nodes_v2.dart';
import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_device_setting.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_triggers.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_sealed_prefs.dart';
import 'package:private_agent/services/haley_setting_bridge.dart';
import 'package:private_agent/services/haley_setting_routes.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('a legacy Wi-Fi draft cannot run; replaces only after confirmation', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    final session = StudioSession(prefs: () async => prefs);
    final editor = NodeEditorController(definitions: session.registry, codec: session.codec);
    const key = 'turn on Wi-Fi at Home';
    const kind = StudioTriggerKind.place;
    final trigger = editor.nextId('n');
    editor.addNode(session.registry.instantiate(kind.nodeType, id: trigger,
        position: Offset.zero, data: {'when': 'arrive', 'place': 'Home'}));
    final action = editor.nextId('n');
    editor.addNode(session.registry.instantiate('tool.jarvis', id: action,
        position: const Offset(0, 220), data: {'command': 'turn on Wi-Fi'}));
    expect(editor.connect(PortRef(trigger, 'out'), PortRef(action, 'after')), isNotNull);
    final wire = jsonEncode(session.codec.encode(GraphDocument(graph: editor.graph, meta: {'name': key})));
    editor.dispose();
    expect(await HaleySealedPrefs.write(prefs, 'haley.studio.graphs.v1', jsonEncode({key: wire})), isTrue);
    await session.load();
    final triggers = StudioTriggers(session: session, prefs: () async => prefs,
        events: const Stream.empty(), places: () async => [{'name': 'Home'}]);
    StudioVoice.triggerVoiceForTest = StudioVoice(session, triggers);
    addTearDown(() {
      HaleyQuestions.instance.clear();
      StudioVoice.triggerVoiceForTest = null;
      triggers.dispose();
      session.dispose();
    });
    await session.runSavedQuietly(key, 'fixture arrival', still: () => true, mayAct: () async => true);
    expect(session.status, contains('older Wi-Fi step cannot verify the change'));
    await h.screen('when I get home turn on wifi');
    await h.screen('no');
    expect(session.savedWire(key), wire);
    await h.screen('when I get home turn on wifi');
    await h.screen('yes');
    expect(session.savedWire(key), contains('tool.wifi_on'));
    expect(await session.savedWires(), hasLength(1));
  });

  for (final value in [true, false]) {
    final state = value ? 'on' : 'off';
    test('named arrival checks the exact Wi-Fi $state effect', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final prefs = await SharedPreferences.getInstance();
      final session = StudioSession(prefs: () async => prefs);
      await session.load();
      var unlocked = true;
      final triggers = StudioTriggers(session: session, prefs: () async => prefs,
          events: const Stream.empty(), ask: (_) async => true, unlocked: () async => unlocked,
          places: () async => [{'name': 'Home'}]);
      await triggers.load();
      StudioVoice.triggerVoiceForTest = StudioVoice(session, triggers);
      HaleySettingBridge.builtForTest = true;
      await prefs.setBool(HaleySettingBridge.gateKey, true);
      var wifi = !value, readable = true, drop = false;
      var reads = 0;
      final writes = <String>[];
      final routes = HaleySettingRoutes(send: (cmd) async {
        switch (cmd) {
          case 'getprop ro.build.fingerprint':
            return (sent: true, out: 'test-device');
          case 'cmd wifi status':
            reads++;
            final reported = wifi ? 'enabled' : 'disabled';
            return (sent: readable, out: readable ? 'Wifi is $reported' : null);
          case 'cmd wifi set-wifi-enabled enabled':
          case 'cmd wifi set-wifi-enabled disabled':
            writes.add(cmd);
            wifi = cmd.endsWith('enabled');
            if (drop) readable = false;
            return (sent: true, out: drop ? null : '');
          default:
            throw StateError('Unexpected command: $cmd');
        }
      })..settle = Duration.zero;
      StudioDeviceSettings.routesForTest = routes;
      addTearDown(() {
        HaleyQuestions.instance.clear();
        HaleySettingBridge.builtForTest = null;
        StudioVoice.triggerVoiceForTest = null;
        StudioDeviceSettings.routesForTest = null;
        triggers.dispose();
        session.dispose();
      });
      const kind = StudioTriggerKind.place;
      final request = 'when I get home turn $state wifi';
      final go = value ? h.screen : h.card;
      await go(request);
      expect(h.spoken, contains('verified as a direct setting'));
      expect(h.spoken, contains('when you arrive at Home'));
      await go('yes');
      final key = session.savedTriggers().single.workflow;
      expect(key, 'turn $state Wi-Fi at Home');
      expect(session.savedWire(key), contains('tool.wifi_$state'));
      expect(writes, isEmpty);
      expect(await triggers.context(kind, 'arrive', 'Home'), isEmpty);
      expect(await triggers.setOn(kind, true), isTrue);
      expect(await triggers.context(kind, 'arrive', 'Not Home'), isEmpty);
      expect(await triggers.context(kind, 'leave', 'Home'), isEmpty);

      Future<void> run() async {
        await session.runSavedQuietly(key, 'fixture arrival',
          still: () => triggers.isOn(kind), mayAct: () async => unlocked);
      }
      await run();
      expect(writes, isEmpty, reason: 'the workflow cannot prove or use an unverified route');
      expect(await routes.use('wifi', value), SettingSet.done);
      writes.clear();
      wifi = !value;

      unlocked = false;
      expect(await triggers.context(kind, 'arrive', 'Home'), [key]);
      for (var i = 0; i < 100 && triggers.recent.every((s) => !s.contains('waits until')); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(writes, isEmpty);
      expect(triggers.recent, contains(contains('waits until the phone is unlocked')));
      unlocked = true;
      final before = reads;
      await triggers.release();
      for (var i = 0; i < 100 && (writes.isEmpty || session.running); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final mode = value ? 'enabled' : 'disabled';
      final command = 'cmd wifi set-wifi-enabled $mode';
      expect(wifi, value);
      expect(writes, [command]);
      expect(reads - before, greaterThanOrEqualTo(2), reason: 'starting state and a matching readback');
      expect(session.status, contains('Finished'));

      writes.clear();
      await run();
      expect(writes, isEmpty, reason: 'already at the requested value');
      wifi = !value;
      await prefs.setBool(HaleySettingBridge.gateKey, false);
      await run();
      expect(writes, isEmpty, reason: 'revoked setting switch');
      await prefs.setBool(HaleySettingBridge.gateKey, true);
      readable = false;
      await run();
      expect(writes, isEmpty, reason: 'unreadable before');
      readable = true;
      drop = true;
      await run();
      expect(writes, [command], reason: 'never try a second write when transport is lost');
      expect(session.status, contains('could not confirm'));
      expect(session.status, contains('No retry'));

      writes.clear();
      wifi = !value;
      readable = true;
      drop = false;
      expect(await session.addStepToSaved(key, 'in.text', {'text': 'Edited'}), isTrue);
      await run();
      expect(session.status, contains('no current Wi-Fi approval'));
      expect(writes, isEmpty);
    });
  }
}
