import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_multi_request.dart';

void main() {
  test('explicit list introductions use the normal ordered queue', () {
    for (final lead in ['brain dump', 'Multitask for me', 'Do all of these',
      'I have a few things', 'Hey Haley, please do the following']) {
      final steps = HaleyMultiRequest.split('$lead: show the timer; turn on the flashlight');
      expect(steps, ['show the timer', 'turn on the flashlight'], reason: lead);
    }
    expect(HaleyMultiRequest.split('Tell me a few things about Paris'), isNull);
    expect(HaleyMultiRequest.split('a few things about Paris'), isNull);
  });

  test('ambiguous explicit lists offer the shared queue help without guessing actions', () async {
    const ambiguous = 'Brain dump: something about my plans and a note';
    final reply = await answerRetiredMultitaskHelp(ambiguous);
    expect(reply?.spoken, contains('Nothing ran'));
    for (final surface in [false, true]) {
      final route = firstSliceAnswerers(withoutScreen: surface)
          .singleWhere((entry) => entry.answerer.name == 'multitask_help');
      expect(route.wants(ambiguous), isTrue);
      expect(route.wants('multitasking is bad for focus'), isFalse);
      expect(route.wants('Tell me a few things about Paris'), isFalse);
      expect(route.wants('Brain dump:show the timer; turn on the flashlight'), isFalse);
    }
    expect(HaleyMultiRequest.split('Brain dump:show the timer; turn on the flashlight'),
        ['show the timer', 'turn on the flashlight']);
  });

  List<String>? s(String t) => HaleyMultiRequest.split(t);

  test('a second volume or brightness takes the verb of the first', () {
    expect(s('set the volume to max and the brightness to half'), ['set the volume to max', 'set the brightness to half']);
    expect(s('turn the brightness down and the volume up'), ['turn the brightness down', 'turn the volume up']);
    expect(s('set the volume to max'), isNull);
  });

  test('remarks are part of the request, not jobs of their own', () {
    expect(HaleyMultiRequest.split("No, that's not right. That's like a humanoid goat. I want an actual goat ring address"), isNull);
    expect(HaleyMultiRequest.split("Make a picture of a dog. It should be brown"), isNull);
    expect(HaleyMultiRequest.split("Turn on the flashlight. It's dark in here. Set a timer for five minutes"),
        ["Turn on the flashlight. It's dark in here", 'Set a timer for five minutes']);
  });

  test('splits several commands in order', () {
    expect(s('Set a timer for ten minutes, turn on the flashlight and then tell me the weather'),
        ['Set a timer for ten minutes', 'turn on the flashlight', 'tell me the weather']);
    expect(s('turn on the torch and play some music'), ['turn on the torch', 'play some music']);
    expect(s("what's the time; mute the phone"), ["what's the time", 'mute the phone']);
    expect(s('Please lock the screen. Then remind me at five to call mum'),
        ['lock the screen', 'remind me at five to call mum']);
  });

  test('the old multitask words are only a way into the same queue', () {
    expect(s('brain dump: call mum and email Bob'), ['call mum', 'email Bob']);
    expect(s('multitask this: call mum, then email Bob'), ['call mum', 'email Bob']);
  });

  test('one request stays whole', () {
    expect(s('text mum and dad that I am late'), isNull);
    expect(s('add salt and pepper to my shopping list'), isNull);
    expect(s('remind me to buy milk and call the bank'), isNull);
    expect(s('open youtube and search for cats'), isNull);
    expect(s('send "turn left and then stop" to Sam'), isNull);
    expect(s('what is the weather'), isNull);
  });

  test('open app then a standalone command splits; free text splits only on strong words', () {
    expect(s('open spotify and turn the volume up'), ['open spotify', 'turn the volume up']);
    expect(s('note that the car is in bay 4 and then set an alarm for 7'),
        ['note that the car is in bay 4', 'set an alarm for 7']);
    expect(s('a, b, c, d, e, f, g, h; one two; three four; five six; seven eight; nine ten; eleven twelve; thirteen'),
        hasLength(greaterThan(HaleyMultiRequest.maxSteps)));
  });

  test('each thing to make is its own step; one scene stays one picture', () {
    expect(s('make a picture of a red barn and make a picture of a blue boat and what is 9 times 9'),
        ['make a picture of a red barn', 'make a picture of a blue boat', 'what is 9 times 9']);
    expect(s('make six pictures of a cow'), List.filled(6, 'make a picture of a cow'));
    expect(s('make pictures of a red barn and a blue boat'), ['make a picture of a red barn', 'make a picture of a blue boat']);
    expect(s('draw images of a fox, an owl and a hare'), ['draw an image of a fox', 'draw an image of an owl', 'draw an image of a hare']);
    expect(s('make a picture of a red barn and another of a blue boat'), ['make a picture of a red barn', 'make a picture of a blue boat']);
    expect(s('make a song about rain and make 2 pictures of a fox'), ['make a song about rain', 'make a picture of a fox', 'make a picture of a fox']);
    expect(s('draw a cat and tell me a joke'), ['draw a cat', 'tell me a joke']);
    // One scene, or words that only look like a command, stay one request.
    expect(s('make a picture of a cat and a dog'), isNull);
    expect(s('make a picture of a sky and open sea'), isNull);
    expect(s('make a picture of a boy and what he dreams'), isNull);
    expect(s('text mum I am late and call dad'), isNull);
  });
}
