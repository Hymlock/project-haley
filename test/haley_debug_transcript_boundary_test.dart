import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wake panel logs fixed phases only and keeps the debuggable private-turn guard', () {
    final source = File(
      'android/app/src/main/java/com/local/haley/agent/HaleyAssistantSessionService.java',
    ).readAsStringSync();
    expect(source, contains('ApplicationInfo.FLAG_DEBUGGABLE'));
    final trace = RegExp(
      r'if \(debugSpeech && unlocked\(\) && memoryAck == null\s*&& android\.os\.SystemClock\.elapsedRealtime\(\) >= privateDraftUntil\s*&& !PRIVATE_HEARD\.matcher\(words\)\.find\(\) && !PRIVATE_LIST_WORDS\.matcher\(words\)\.find\(\)\s*&& !messageWords\) \{\s*panelLog\("request normalized"\);\s*heardAt = android\.os\.SystemClock\.elapsedRealtime\(\);\s*\} else \{\s*panelLog\("request received"\);',
      dotAll: true,
    );
    expect(trace.allMatches(source), hasLength(1));

    expect(source, isNot(matches(RegExp(r'panelLog\([^;]*(?:\+ said|\+ words|getMessage\s*\()'))));
  });

  test('foreground recognition logs a fixed event under the same private-turn guard', () {
    final source = File('lib/services/jarvis_service.dart').readAsStringSync();
    final trace = RegExp(
      r'if \(kDebugMode && localWake &&\s*_wakeMemory\?\.awaitingAnswer != true && typedMemoryReadBack == null &&\s*!HaleyMessageRoute\.waiting &&\s*OwnerMemory\.commandOf\(trimmed\) == MemoryCommand\.none &&\s*!HaleyAccountRoute\.instance\.touches\(HaleyHeard\.normalize\(trimmed\)\) &&\s*!_privateDebugSpeech\.hasMatch\(trimmed\)\) \{\s*debugPrint\(.*?\);\s*\}',
      dotAll: true,
    );
    expect(trace.allMatches(source), hasLength(1));
    expect(trace.firstMatch(source)!.group(0),
        contains("debugPrint('[JarvisService] Recognized speech');"));

    expect(source, isNot(matches(RegExp(
      r'debugPrint\([^;]*\$\{?(?:trimmed|words|candidates|answer|command|said)\b',
    ))));
  });
}