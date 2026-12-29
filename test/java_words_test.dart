// The wake card's own word rules are plain Java. Their checks run here with everything else.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const java = 'android/app/src/main/java/com/local/haley/agent';
  String? tool(String name) {
    final file = Platform.isWindows ? '$name.exe' : name;
    final home = Platform.environment['JAVA_HOME'];
    for (final dir in [
      if (home != null) '$home/bin',
      ...(Platform.environment['PATH'] ?? '').split(Platform.isWindows ? ';' : ':'),
    ]) {
      if (dir.isNotEmpty && File('$dir/$file').existsSync()) return '$dir/$file';
    }
    return null;
  }

  final javac = tool('javac'), run = tool('java');
  test('tapping and picking by voice: the words', () {
    final out = Directory.systemTemp.createTempSync('haley-java-words');
    addTearDown(() => out.deleteSync(recursive: true));
    const names = ['HaleyScreenTapWords', 'HaleyPicks', 'HaleyTaughtWords', 'HaleySecondReading', 'HaleyChipRest', 'HaleySpeechParts', 'HaleyAlarmProof', 'HaleyOrbState', 'HaleyPalette', 'HaleyDictationWords'];
    final made = Process.runSync(javac!, ['-encoding', 'UTF-8', '-d', out.path,
      for (final n in names) ...['$java/$n.java', 'tool/${n}Test.java']]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    for (final n in names) {
      final ran = Process.runSync(run!, ['-ea', '-cp', out.path, 'com.local.haley.agent.${n}Test']);
      expect(ran.exitCode, 0, reason: '$n: ${ran.stderr}');
    }
  }, skip: javac == null || run == null ? 'NO JAVA COMPILER: the wake card word tests did not run. Install a JDK or set JAVA_HOME' : false);
}
