// Every fixed secret name Dart uses is one the phone's key store takes: "forget_key" was refused, so
// forgotten things left no mark on a real phone (Dec 13).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the key store takes every fixed name', () {
    final kt = File('android/app/src/main/kotlin/com/privateagent/private_agent/HaleySecrets.kt').readAsStringSync();
    final names = RegExp(r'NAMES = setOf\(([^)]*)\)').firstMatch(kt)![1]!;
    final used = <String>{};
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final s = f.readAsStringSync();
      if (!s.contains('HaleySecrets')) continue;
      for (final m in RegExp(r"'([a-z]+(?:_[a-z]+)*_(?:token|key|secret))'").allMatches(s)) {
        final name = m[1]!, at = RegExp("HaleySecrets(?:\\.instance)?\\.(?:read|write|put|get|remove|save)\\w*\\(\\s*'$name'|_\\w*(?:name|key|secret|token)\\w* = '$name'", caseSensitive: false);
        if (at.hasMatch(s)) used.add(name);
      }
    }
    expect(used, contains('forget_key'));
    expect([for (final n in used) if (!names.contains('"$n"') && !n.startsWith('model_key')) n], isEmpty);
  });
}
