import 'dart:io';

import 'package:private_agent/services/haley_wake_phrase.dart';

void main() {
  final wake = HaleyWakePhrase(HaleyWakePhrase.defaultDisplay);
  final examples = <String, String?>{
    '': null,
    'Hey': null,
    'Hey Haley': '',
    'Hey, Haley!': '',
    'HEY HALEY, Open YouTube!': 'Open YouTube!',
    'Hey Haley — play music': 'play music',
    '  Hey    Haley: What is 2 + 2? ': 'What is 2 + 2?',
    'Hey.Haley. list my pictures': 'list my pictures',
    'Hey Haleyson, play music': null,
    'Hey Haleys': null,
    'Hey_Haley': null,
    'Hey Haley/competitor': null,
    'Tell me about Hey Haley': null,
    '"Hey Haley", said Maya': null,
    'Hey Google, open YouTube': null,
    'Jarvis open YouTube': null,
    'Haley play music': null,
    'Hey, Hey Haley': null,
  };
  var count = 0;
  void expect(bool okay, String caseName) {
    if (!okay) throw StateError('Failed: $caseName');
    count++;
  }

  for (final example in examples.entries) {
    expect(wake.extract(example.key) == example.value, example.key);
  }
  final changed = HaleyWakePhrase('  Bonjour   Étoile  ');
  expect(changed.display == 'Bonjour Étoile', 'normalized display');
  expect(
    changed.extract('Bonjour, ÉTOILE : Montre la photo.') == 'Montre la photo.',
    'custom wake command',
  );
  expect(
    changed.extract('Hey Haley: read') == null,
    'previous phrase disabled',
  );
  expect(
    HaleyWakePhrase('Haley').extract('Haley! take a note') == 'take a note',
    'single word configured',
  );
  expect(
    wake.extract('Hey Haley ${List.filled(2300, 'a').join()}') == null,
    'oversized transcript rejected',
  );
  for (final invalid in [
    '12',
    '',
    'Hi/Alice',
    'hey\nalice',
    'one two three four five six',
    '0000',
  ]) {
    var refused = false;
    try {
      HaleyWakePhrase(invalid);
    } on FormatException {
      refused = true;
    }
    expect(refused, 'invalid candidate rejected: $invalid');
  }
  stdout.writeln('PASS: $count wake transcript checks');
}
