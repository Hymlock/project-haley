import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/app_launcher_service.dart';

// An app that is there but did not come up is never told as "no such app" (owner's phone, Dec 30:
// "I couldn't find a calendar app" when Calendar is installed and the phone would not start it).
void main() {
  test('the words for an app that did not come up', () {
    expect(AppLauncherService.notUpWords('your calendar'), "I asked Android to open your calendar, but it didn't come up.");
  });

  test('every opener that can find an app tells "did not come up" apart', () {
    final launcher = File('lib/services/app_launcher_service.dart').readAsStringSync();
    expect(RegExp(r'notUp = ').allMatches(launcher).length, greaterThanOrEqualTo(3), reason: 'cleared, set for the calendar, set for any app');
    for (final f in ['lib/services/haley_first_slice.dart', 'lib/pipeline_studio/studio_services.dart']) {
      expect(File(f).readAsStringSync(), contains('notUp'), reason: f);
    }
  });

  test('the shell way in has the same default on both sides', () {
    final dart = File('lib/services/haley_shell.dart').readAsStringSync();
    expect(dart, contains('getBool(switchKey) ?? true'));
    for (final f in ['android/app/src/main/java/com/local/haley/agent/HaleyAdbShell.java', 'android/app/src/main/kotlin/com/privateagent/private_agent/ShizukuFiles.kt']) {
      expect(File(f).readAsStringSync(), matches(RegExp(r'"flutter\.haley_skill_shell",\s*true')), reason: f);
    }
  });
}
