import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('picture follow-ups reuse a bounded request, never send on their own', () {
    String? follow(String t)=>HaleyContinuation.pictureFollow('make a picture of a fox',t);
    expect(follow('make it wider'),'make a wide picture of a fox');
    expect(follow('change the style to watercolor'),contains('fox in watercolor style'));
    expect(follow('another one like that'),'make a picture of a fox');
    expect(follow('share it'),'share my last picture');
    expect(follow('save it'),'save my last picture');
    expect(follow('share it with Ann'),isNull);
  });
  const soon = Duration(seconds: 10);
  bool may(String said, String reply, {String? earlier = 'send Gabriel a text message', Duration age = soon}) =>
      HaleyContinuation.mayContinue(said: said, earlier: earlier, hayleyReply: reply, age: age);

  test('a picture can be put right after it came out', () async {
    SharedPreferences.setMockInitialValues({});
    final now = DateTime(2026, 12, 12, 1, 13, 30);
    const earlier = 'Make me a picture of a goat wearing a dress';
    const said = "No, that's not right. That's like a humanoid goat. I want an actual goat ring address";
    await HaleyOpenTurn.write(request: earlier, reply: 'I am making it.', by: HaleyOpenTurn.card, at: now.subtract(const Duration(minutes: 3)));
    final made = (request: earlier, at: now.subtract(const Duration(seconds: 42)));
    late String asked;
    Future<String> go(Future<String> Function(String) ask, {DateTime? at, String words = said}) =>
        HaleyOpenTurn.resolve(words, by: HaleyOpenTurn.card, ask: ask, now: at ?? now, made: made);
    expect(await go((p) async {
      asked = p;
      return 'REQUEST: Make me a picture of an actual goat wearing a dress';
    }), 'Make me a picture of an actual goat wearing a dress');
    expect(asked, allOf(contains(earlier), contains('humanoid')));
    // Without a model the owner's own words go to the same maker.
    expect(await go((_) async => throw StateError('none')), 'Make me a picture of an actual goat ring address');
    // Later, or about something else, the words stand alone.
    expect(await go((_) async => 'REQUEST: x', at: now.add(const Duration(minutes: 20))), said);
    expect(await go((_) async => 'REQUEST: x', words: 'turn on the flashlight'), 'turn on the flashlight');
  });

  test('words after a question from Haley may be its answer, whatever the feature', () {
    expect(may('test message', 'What would you like the message to say?'), isTrue);
    expect(may('Millbrook', 'I do not know where you are. Which town?', earlier: 'what is the nearest town'), isTrue);
    expect(may('test message', 'What would you like the message to say?', age: const Duration(minutes: 5)), isFalse);
    expect(may('test message', 'What would you like the message to say?', earlier: null), isFalse);
  });

  test('a bare yes or no is left to whoever asked', () {
    for (final a in ['yes', 'No.', 'okay', 'never mind', 'go ahead']) {
      expect(may(a, 'Shall I turn on online features?'), isFalse, reason: a);
    }
  });

  test('a correction of the last request is noticed without a question', () {
    expect(may('no the grapes of wrath', 'I do not have anything about that.'), isTrue);
    expect(may('I meant the one in Riverton', 'The nearest one is in Millbrook.'), isTrue);
    expect(may('what is the weather', 'The nearest one is in Millbrook.'), isFalse);
    expect(may('no the grapes of wrath', 'I do not have anything about that.', age: const Duration(minutes: 3)), isFalse);
  });

  test('the model reply is read as a full request or as new', () {
    expect(HaleyContinuation.read('REQUEST: send Gabriel a text message saying test message'),
        'send Gabriel a text message saying test message');
    expect(HaleyContinuation.read('Sure.\nrequest: "look up the book The Grapes of Wrath."'),
        'look up the book The Grapes of Wrath');
    expect(HaleyContinuation.read('NEW'), isNull);
    expect(HaleyContinuation.read('I think the owner wants a message.'), isNull);
  });

  test('an exact position never reaches the model that joins two requests', () {
    expect(HaleyOpenTurn.withoutPlace('You are at 45.51520, -122.67840, to within about 8 meters.'), 'You are at that spot, to within about 8 meters.');
    expect(HaleyOpenTurn.withoutPlace('It is 3.5, not 4.25.'), 'It is 3.5, not 4.25.');
  });

  group('one open request for the screen and the card', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('an answer heard by the card joins a request the screen took', () async {
      await HaleyOpenTurn.write(
          request: 'send Gabriel a text message', reply: 'What would you like the message to say?', by: HaleyOpenTurn.screen);
      String? asked;
      final whole = await HaleyOpenTurn.resolve('test message', by: HaleyOpenTurn.card, ask: (p) async {
        asked = p;
        return 'REQUEST: send Gabriel a text message saying test message';
      });
      expect(whole, 'send Gabriel a text message saying test message');
      expect(asked, contains('send Gabriel a text message'));
    });

    test('new words that stand alone are left as said, and the model is not asked', () async {
      await HaleyOpenTurn.write(request: 'what time is it', reply: 'It is 3 PM.', by: HaleyOpenTurn.card);
      var calls = 0;
      final whole = await HaleyOpenTurn.resolve('open the camera', by: HaleyOpenTurn.screen, ask: (p) async {
        calls++;
        return 'NEW';
      });
      expect(whole, 'open the camera');
      expect(calls, 0);
    });

    test('a slow or missing model leaves the words as said', () async {
      await HaleyOpenTurn.write(request: 'look up the wraths of grape', reply: 'I found nothing.', by: HaleyOpenTurn.screen);
      final whole = await HaleyOpenTurn.resolve('no the grapes of wrath',
          by: HaleyOpenTurn.screen, ask: (p) async => throw StateError('no model'));
      expect(whole, 'no the grapes of wrath');
    });

    test('an old request is not continued', () async {
      await HaleyOpenTurn.write(
          request: 'send Gabriel a text', reply: 'What should it say?', by: HaleyOpenTurn.screen,
          at: DateTime.now().subtract(const Duration(minutes: 10)));
      expect(await HaleyOpenTurn.resolve('hello there', by: HaleyOpenTurn.card, ask: (p) async => 'REQUEST: x'), 'hello there');
    });
  });

  test('a plain command after a question stands on its own (owner, Dec 8: go home after a story)', () {
    for (final said in ['go home', 'Go to the home screen', 'open Google Calendar', 'Haley, open calendar']) {
      expect(HaleyContinuation.mayContinue(said: said, earlier: 'tell me a quick story', hayleyReply: 'Want another one?', age: Duration.zero), isFalse, reason: said);
    }
    expect(HaleyContinuation.mayContinue(said: 'a longer one', earlier: 'tell me a quick story', hayleyReply: 'Want another one?', age: Duration.zero), isTrue);
  });
}
