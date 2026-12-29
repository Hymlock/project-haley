import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_phrasing.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner, Dec 6: "It just sounds robotic to keep saying the same things over and over again",
/// "an organic paraphrase run through the speech model", "user experience caching should
/// always be provided", and "you can ask her for specific details if you need to".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a dot inside a web address or a number does not end a sentence', () {
    final ph = HaleyPhrasing.forTest(random: Random(3));
    expect(ph.summarize('Here is the QR code for https://example.com/menu.'), startsWith('Here is the QR code for a link on example.com. '));
    expect(ph.summarize('You walked 3.5 miles today. Well done!'), 'You walked 3.5 miles today. Well done!');
    expect(ph.vary('It is 72.4 degrees. Is that right? Yes'), 'It is 72.4 degrees. Is that right? Yes');
  });

  test('first time as written; repeats come from the model-made cache, never the same twice', () async {
    var calls = 0;
    final ph = HaleyPhrasing.forTest(
      random: Random(3),
      model: (_, line) async {
        calls++;
        return ['I need the internet for that, but online features are off.',
          'Online features are off, and that needs the internet.',
          'Sorry, that needs the internet.', // drops "off": refused
          'That one needs the internet, and my online features are switched off.'][(calls - 1) % 4];
      },
    )..fillDelay = Duration.zero;
    const line = 'That needs the internet, and my online features are off.';
    expect(await ph.forSpeech(line), line);
    expect(calls, 0, reason: 'speaking never waits on the model');
    await ph.fill();
    expect(ph.cached(line), hasLength(3));
    expect(ph.cached(line), isNot(contains('Sorry, that needs the internet.')));
    String? last;
    for (var i = 0; i < 6; i++) {
      ph.prepared('');
      final said = await ph.forSpeech(line);
      expect(said, isNot(last));
      expect(said.toLowerCase(), contains('internet'));
      last = said;
    }
  });

  test('the check keeps meaning: questions, negations, numbers and names', () {
    expect(HaleyPhrasing.keeps('Want me to turn them on?', 'Shall I switch them on?'), isNotNull);
    expect(HaleyPhrasing.keeps('Want me to turn them on?', 'Turning them on.'), isNull);
    expect(HaleyPhrasing.keeps('I will not guess.', 'I will guess.'), isNull);
    expect(HaleyPhrasing.keeps('It takes 5 minutes.', 'It takes a few minutes.'), isNull);
    expect(HaleyPhrasing.keeps('Calling Ana now.', 'Ringing her now.'), isNull);
  });

  test('a cache miss uses light variety; personal lines are never cached', () async {
    final ph = HaleyPhrasing.forTest(random: Random(2));
    expect(await ph.forSpeech('One moment.'), 'One moment.');
    ph.prepared('');
    expect(await ph.forSpeech('One moment.'), isNot('One moment.'));
    expect(HaleyPhrasing.cacheable('Calling Ana now.'), isFalse);
    expect(HaleyPhrasing.cacheable('It is 5 PM.'), isFalse);
    expect(HaleyPhrasing.cacheable('One moment.'), isTrue);
  });

  test('a new personality makes the cache stale', () async {
    var persona = 'a';
    final ph = HaleyPhrasing.forTest(persona: () => persona, model: (_, l) async => 'Just a second.')
      ..fillDelay = Duration.zero;
    await ph.forSpeech('One moment.');
    await ph.fill();
    expect(ph.cached('One moment.'), isNotEmpty);
    persona = 'b';
    expect(ph.cached('One moment.'), isEmpty);
  });

  test('long or technical replies: short summary, then the details on request', () async {
    SharedPreferences.setMockInitialValues({});
    final ph = HaleyPhrasing.forTest();
    final story = List.generate(60, (i) => 'Sentence $i of the story is here.').join(' ');
    expect(await ph.forSpeech(story), story, reason: 'everything is said in full until the owner asks for short answers');
    expect(await ph.details('read the full thing'), story);
    expect(await ph.forSpeech('It is in /storage/emulated/0/Haley/Reports/q3_summary.pdf now.'), 'It is in q3 summary now.');
    await ph.setShortAnswers(true);
    const reply = 'Saved your report to /storage/emulated/0/Haley/Reports/q3_summary.pdf and shared it.';
    final said = await ph.forSpeech(reply);
    expect(said, isNot(contains('/storage')));
    expect(said, contains('q3 summary'));
    expect(ph.wantsDetails('what was the file path?'), isTrue);
    expect(await ph.details('what was the file path?'), '/storage/emulated/0/Haley/Reports/q3_summary.pdf');
    final long = List.generate(40, (i) => 'Line $i of the answer is here.').join(' ');
    await ph.forSpeech(long);
    final first = (await ph.details('read the full thing'))!;
    expect(first, endsWith('Say "keep going" for more.'));
    expect(ph.wantsDetails('keep going'), isTrue);
    var rest = '';
    for (var i = 0; i < 5 && ph.wantsDetails('keep going'); i++) {
      rest = (await ph.details('keep going'))!;
    }
    expect(rest, contains('Line 39'));
    expect(ph.wantsDetails('what time is it'), isFalse);
  });

  test('wake panel answers explicit details with or without a prior summary', () async {
    final ph = HaleyPhrasing.forTest();
    expect(ph.wantsPanelDetails('Give me the details.'), isTrue);
    expect(await ph.panelDetails('Give me the details.'), contains('do not have a recent reply'));
    expect(ph.wantsPanelDetails('keep going'), isFalse);
    expect(ph.wantsPanelDetails('what was the file path?'), isFalse);
    ph.forPanel('Saved your report to /storage/emulated/0/Haley/Reports/q3_summary.pdf.');
    expect(await ph.panelDetails('give me the details'), contains('q3_summary.pdf'));
  });

  test('the switch turns it all off; forgetting clears cached wordings', () async {
    final ph = HaleyPhrasing.forTest(model: (_, l) async => 'Just a second, please.')..fillDelay = Duration.zero;
    await ph.forSpeech('One moment please.');
    await ph.fill();
    expect(ph.cached('One moment please.'), isNotEmpty);
    ph.forgotten('second');
    expect(ph.cached('One moment please.'), isEmpty);
    await ph.setEnabled(false);
    expect(await ph.forSpeech('See /storage/emulated/0/a/b/c.txt'), 'See /storage/emulated/0/a/b/c.txt');
  });
}
