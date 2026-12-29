import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_shell.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/haley_skill_phone.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Dec 12: Android's hard stop wipes an app's alarms. Closing the Clock must never cost the owner one.
void main() {
  test('both engines end an app the same way, its alarms kept', () {
    final said = HaleyShell.endApp('a.clock');
    expect(said, 'am stop-app a.clock; pidof a.clock >/dev/null && am kill a.clock');
    final java = File('android/app/src/main/java/com/local/haley/agent/HaleyAdbShell.java').readAsStringSync();
    final body = java.substring(java.indexOf('static String endApp('), java.indexOf('/** Runs one command with'));
    final built = RegExp(r'"([^"]*)"|\bpkg\b').allMatches(body.substring(body.indexOf('return')))
        .map((m) => m[1] ?? 'a.clock').join();
    expect(built, said);
  });

  for (final (name, left, told) in [
    ('gone', 'HALEY_GONE', startsWith('I closed')),
    ('still there', '', isNot(contains('I closed'))),
    ('the phone answers with an error', '/system/bin/sh: pidof: not found', isNot(contains('I closed'))),
    ('no answer', null, isNot(contains('I closed'))),
  ]) {
    test('closing what she started, $name: only what was seen is said, and nothing harder is tried', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({'haley_skill_shell': true});
      final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final ran = <String>[];
      bus.setMockMethodCallHandler(const MethodChannel('haley/adb'), (call) async {
        if (call.method != 'run') return false;
        final command = '${(call.arguments as Map)['command']}';
        ran.add(command);
        return command.startsWith('pidof') ? left : '';
      });
      addTearDown(() => bus.setMockMethodCallHandler(const MethodChannel('haley/adb'), null));
      HaleySkillPhone.lastStarted = 'a.clock';
      addTearDown(() => HaleySkillPhone.lastStarted = null);
      expect(await HaleySkillPhone.closeAnswer('close it'), told);
      expect(ran.where((c) => !c.startsWith('pidof')), [HaleyShell.endApp('a.clock')]);
    });
  }

  test('named apps use the launcher catalog in both engines and honor shell off', () async {
    final bus=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const apps=MethodChannel('haley/voice_apps'),adb=MethodChannel('haley/adb');
    bus.setMockMethodCallHandler(apps,(call)async=>[{'label':'Chrome','package':'com.android.chrome'}]);
    var calls=0;
    bus.setMockMethodCallHandler(adb,(call)async{
      if(call.method!='run') return false;
      calls++;
      final command=(call.arguments as Map)['command'] as String;
      return command.startsWith('pidof')?'HALEY_GONE':'';
    });
    addTearDown((){
      HaleySkillPhone.lastStarted=null;
      for(final channel in [apps,adb]) {bus.setMockMethodCallHandler(channel,null);}
    });
    SharedPreferences.setMockInitialValues({'haley_skill_shell':true});
    for(final visible in [false,true]){
      HaleySkillPhone.lastStarted='com.android.chrome';
      expect(await HaleySkillPhone.closeAnswer('close Chrome',inApp:visible),'I closed Chrome.');
    }
    expect(calls,4);
    SharedPreferences.setMockInitialValues({'haley_skill_shell':false});
    HaleySkillPhone.lastStarted='com.android.chrome';
    await HaleySkillPhone.closeAnswer('close Chrome');
    expect(calls,4);
  });

  test('close all uses Android recents without promising that background services stopped', () async {
    var clears=0;
    final commands=HaleyStandardCommands(closeRecents:()async{clears++;return true;});
    final result=await commands.answer('close all my apps');
    expect(result?.spoken,contains('cleared your recent apps'));
    expect(clears,1);
  });

  test('nothing in Haley stops an app the hard way', () {
    final hard = [
      for (final root in ['lib', 'android/app/src/main'])
        for (final f in Directory(root).listSync(recursive: true).whereType<File>())
          if (RegExp(r'\.(dart|java|kt)$').hasMatch(f.path) && RegExp(r'force-stop|forceStop').hasMatch(f.readAsStringSync()))
            f.uri.pathSegments.last,
    ];
    expect(hard, isEmpty);
  });
}
