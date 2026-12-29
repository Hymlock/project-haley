import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_skill_book.dart';

/// assets/haley/commands.txt is the speech filter's list of the words requests are made of. It
/// is made from the skill book, so a new skill's words are heard right without anyone adding
/// them by hand. Run with HALEY_WRITE=1 to write the file again after the skill book changes.
void main() {
  test('the request-word list is the skill book\'s own words', () {
    final words = <String>{};
    for (final s in HaleySkillBook.all) {
      for (final phrase in [...s.say, ...s.cues, s.title]) {
        for (final w in phrase.toLowerCase().split(RegExp(r"[^a-z]+"))) {
          if (w.length >= 2) words.add(w);
        }
      }
    }
    final wanted = '# Made from the skill book by test/haley_hearing_commands_test.dart. Do not edit by hand.\n'
        '${(words.toList()..sort()).join('\n')}\n';
    final file = File('assets/haley/commands.txt');
    if (Platform.environment['HALEY_WRITE'] == '1') file.writeAsStringSync(wanted);
    expect(file.existsSync(), isTrue, reason: 'run this test once with HALEY_WRITE=1');
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), wanted,
        reason: 'the skill book changed: run this test with HALEY_WRITE=1');
    expect(words.length, greaterThan(300));
    expect(words, containsAll(['send', 'text', 'message', 'open', 'play', 'app']));
  });
}
