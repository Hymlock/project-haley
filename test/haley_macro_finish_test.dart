import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/workflow_service.dart';
import 'package:private_agent/services/haley_name_match.dart';
import 'package:private_agent/services/haley_taught_skill.dart';
import 'package:private_agent/services/macro_recorder_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A demonstration started in one of Haley's engines is finished by words heard in the other:
/// this engine never started it, the phone says one is running, and the saved note says what.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.privateagent/accessibility');
  final calls = <String>[];
  var recording = true;

  setUp(() {
    calls.clear();
    recording = true;
    SharedPreferences.setMockInitialValues({
      MacroRecorderService.activeKey: jsonEncode({'goal': 'play my album', 'at': 1, 'front': 'com.launcher', 'media': null, 'settings': {}}),
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'isMacroRecording':
          return recording;
        case 'stopMacroRecording':
          recording = false;
          return <Map<Object?, Object?>>[];
      }
      return null;
    });
  });

  for (final said in ['save macro', "that's it", 'Okay, done.', 'stop recording', 'save it as play my other album']) {
    test('"$said" ends a demonstration this engine did not start', () async {
      expect(MacroRecorderService.instance.isRecording, isFalse);
      expect(HaleyHeadlessTurn.macroWants(said), isTrue);
      final reply = await HaleyHeadlessTurn.macroAnswer(said);
      expect(calls, contains('stopMacroRecording'));
      expect(reply, 'I stopped watching, but I did not see anything to learn.', reason: 'nothing was shown in this test');
      expect(MacroRecorderService.instance.isRecording, isFalse);
      expect((await SharedPreferences.getInstance()).getString(MacroRecorderService.activeKey), isNull);
    });
  }

  test('"never mind" stops watching and keeps nothing', () async {
    expect(await HaleyHeadlessTurn.macroAnswer('never mind'), 'I stopped watching and kept nothing.');
    expect(calls, contains('stopMacroRecording'));
  });

  test('the same words are left alone when the phone is not watching', () async {
    recording = false;
    expect(await HaleyHeadlessTurn.macroAnswer('done'), isNull);
    expect(await HaleyHeadlessTurn.macroAnswer("that's it"), isNull);
    expect(calls, isNot(contains('stopMacroRecording')));
  });

  test('macros are listed and deleted by voice, the very one named', () async {
    SharedPreferences.setMockInitialValues({});
    final store = HaleyTaughtSkills.instance;
    await store.load(again: true);
    for (final name in ['test display', 'good night']) {
      await store.keep(TaughtSkill(id: name, name: name, acts: [SkillAct('open_app', {'package': 'a.b', 'label': 'A'})]));
    }
    for (final said in ['what macros do I have', 'What macros do I have?', 'list my macros', 'show me my routines']) {
      expect(HaleyHeadlessTurn.macroWants(said), isTrue, reason: said);
      expect(await HaleyHeadlessTurn.macroAnswer(said), 'You have 2 macros: good night, test display.');
    }
    expect(await HaleyHeadlessTurn.macroAnswer('delete the macro lunch'), contains('no macro called "lunch"'));
    expect(await HaleyHeadlessTurn.macroAnswer('forget my gym routine'), isNull, reason: 'goes on to routines, workflows and memory');
    expect(await HaleyHeadlessTurn.macroAnswer('delete the routine lunch'), isNull);
    expect(store.skills, hasLength(2));
    expect(await HaleyHeadlessTurn.macroAnswer('Delete the macro test display'), startsWith('I deleted the macro "test display"'));
    // A workflow of the same name: asked which, and only the one picked goes.
    const flow = JarvisWorkflow(id: 'mine', name: 'Good Night', triggerKeywords: [], description: '', spokenConfirmation: '');
    await WorkflowService.instance.refresh();
    await WorkflowService.instance.learnWorkflow(flow);
    final which = await HaleyHeadlessTurn.macroAnswer('remove my good night routine.');
    expect(which, allOf(contains('the macro good night'), contains('the workflow Good Night')));
    expect(store.skills, hasLength(1), reason: 'nothing goes before the answer');
    expect(await HaleyNameMatch.instance.reply('the workflow good night'), contains('I deleted the workflow Good Night'));
    expect(WorkflowService.instance.workflows.any((w) => w.id == 'mine'), isFalse);
    expect(store.skills, hasLength(1));
    // Nothing else has the name now: the macro is what is meant.
    expect(await HaleyHeadlessTurn.macroAnswer('remove my good night routine.'), startsWith('I deleted the macro "good night"'));
    expect(await HaleyHeadlessTurn.macroAnswer('what macros do I have'), startsWith('You have no macros yet'));
    for (final said in ['delete my alarm', 'forget it was raining', 'what skills do you have', 'what is a macro', 'show me my photos']) {
      expect(HaleyHeadlessTurn.macroWants(said), isFalse, reason: said);
    }
  });
}
