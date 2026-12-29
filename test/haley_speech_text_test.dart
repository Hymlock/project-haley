import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_speech_text.dart';

void main() {
  test('speaks headings and list text, not their Markdown', () {
    expect(
      haleySpeechText('## Options\n- **Luna**\n- _Pearl_'),
      'Options. Luna. Pearl.',
    );
  });
  test('keeps the link label but does not spell the destination', () {
    expect(
      haleySpeechText('[Haley manual](https://example.invalid/a_b)'),
      'Haley manual.',
    );
  });
  test('labels a bare link and drops checklist controls', () {
    expect(
      haleySpeechText('- [x] Ready\n- https://example.invalid'),
      'Ready. a link.',
    );
  });
  test('keeps decimal and math meaning', () {
    expect(
      haleySpeechText('2 * 3 = 6 and 12.5%.'),
      '2 times 3 equals 6 and 12.5 percent.',
    );
  });
  test('does not read out fenced code or its language marker', () {
    expect(
      haleySpeechText('Example:\n\n~~~dart\nprint(1);\n~~~'),
      'Example: There is a code example on screen.',
    );
  });
  test('does not read table pipes or alignment markers', () {
    expect(
      haleySpeechText('| A | B |\n|---|---|\n| 1 | 2 |'),
      'There is a table on screen.',
    );
  });
  test('ordinary contractions and intentional punctuation survive', () {
    expect(
      haleySpeechText("I'm Haley. What's next?"),
      "I'm Haley. What's next?",
    );
  });
  test('empty formatting produces no utterance', () {
    expect(haleySpeechText('---'), '');
  });

  test('generated HUD speech removes Markdown and keeps replies bounded', () {
    expect(haleyGeneratedVoiceReply('**Ready!**'), 'Ready!');
    expect(haleyGeneratedVoiceReply('---'), isNotEmpty);
    final prefix = List.filled(499, 'a').join();
    expect(haleyGeneratedVoiceReply('${prefix}\u{1F680} next'), '$prefix next.');
  });
}
