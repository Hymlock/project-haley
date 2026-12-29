import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/pipeline_studio/studio_session.dart';
import 'package:private_agent/pipeline_studio/studio_triggers.dart';
import 'package:private_agent/pipeline_studio/studio_voice.dart';
import 'package:private_agent/services/haley_code_voice.dart';
import 'package:private_agent/services/haley_code_workspace.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('stop cancels the native scratchpad call and drops a late result', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyQuestions.instance.clear();
    addTearDown(HaleyQuestions.instance.clear);
    final root = await Directory.systemTemp.createTemp('haley-2410-stop-');
    addTearDown(() => root.delete(recursive: true));
    final ws = HaleyCodeWorkspace(root: root);
    await ws.create('Balloon');
    await File('${ws.projectDir!.path}/script.js').writeAsString('6 * 7');
    ws.select('script.js');
    final voice = HaleyCodeVoice(ws)..view.value = CodeView.code;
    final entered = Completer<void>(), finished = Completer<String>();
    final messenger = binding.defaultBinaryMessenger;
    const native = MethodChannel('com.local.haley/studio_script');
    var stops = 0;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'runCode') {
        entered.complete();
        return finished.future;
      }
      expect(call.method, 'stopCode');
      stops++;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
    expect(await voice.answerRun('run this code', allowed: () => true), contains('Run the saved'));
    final running = voice.answerRun('yes', allowed: () => true);
    await entered.future;
    expect(await voice.answerRun('stop the code', allowed: () => true), 'Stopped the code run.');
    expect(stops, 1);
    finished.complete('42');
    expect(await running, isEmpty);
    expect(h.result, isEmpty);
  });

  for (final wake in [false, true]) {
    test('run the exact open JavaScript file from ${wake ? 'wake' : 'screen'}', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      HaleyQuestions.instance.clear();
      addTearDown(HaleyQuestions.instance.clear);
      final root = await Directory.systemTemp.createTemp('haley-2410-code-');
      addTearDown(() => root.delete(recursive: true));
      final ws = HaleyCodeWorkspace(root: root);
      await ws.create('Balloon');
      await File('${ws.projectDir!.path}/script.js').writeAsString('6 * 7');
      ws.select('script.js');
      h.coding = HaleyCodeVoice(ws)..view.value = CodeView.code;
      h.installHandlers();
      var runs = 0;
      h.answers['com.local.haley/studio_script.runCode'] = (args) {
        runs++;
        final body = args as Map;
        expect(body, {'script': '6 * 7', 'input': ''});
        // Evaluate only the fixed arithmetic fixture at the existing native channel boundary.
        final value = Process.runSync('node', ['-p', '6 * 7']);
        expect(value.exitCode, 0);
        return '${value.stdout}'.trim();
      };
      var words = 'run this code';
      if (wake) {
        await h.card(words);
        expect(h.result['launch'], 'haley-app');
        words = h.result['words'] as String;
        expect(runs, 0);
      }
      await h.screen(words);
      expect(h.spoken, contains('Run the saved script.js'));
      expect(runs, 0);
      await h.screen('yes');
      expect(h.spoken, contains('Code result: 42'));
      expect(runs, 1);
    });

    test('save one draft with its trigger from ${wake ? 'wake' : 'screen'}', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      HaleyQuestions.instance.clear();
      final p = await SharedPreferences.getInstance();
      final s = StudioSession(prefs: () async => p);
      await s.load();
      final canvas = s.encode();
      final t = StudioTriggers(session: s, prefs: () async => p,
          places: () async => [{'name': 'Home'}]);
      StudioVoice.triggerVoiceForTest = StudioVoice(s, t);
      addTearDown(() {
        HaleyQuestions.instance.clear();
        StudioVoice.triggerVoiceForTest = null;
        s.dispose();
      });
      var words = 'when I get home turn on wifi';
      final go = wake ? h.card : h.screen;
      await go(words);
      if (wake) expect(h.result['launch'], isNull);
      expect(h.spoken, contains('Workflow: turn on Wi-Fi'));
      expect(h.spoken, contains('when you arrive at Home'));
      expect(await s.savedWires(), isEmpty);
      await go('no');
      expect(await s.savedWires(), isEmpty);
      await go(words);
      await go('yes');
      expect(h.spoken, contains('Saved turn on Wi-Fi at Home'));
      final fresh = StudioSession(prefs: () async => p);
      addTearDown(fresh.dispose);
      await fresh.load();
      final steps = fresh.savedTriggers();
      expect(steps.single.workflow, 'turn on Wi-Fi at Home');
      expect(steps.single.kind, StudioTriggerKind.place);
      expect(steps.single.text('place'), 'Home');
      final wire = fresh.savedWire(steps.single.workflow)!;
      expect(wire, contains('tool.wifi_on'));
      expect(wire, isNot(contains('tool.jarvis')));
      expect(s.encode(), canvas);
    });
  }
}