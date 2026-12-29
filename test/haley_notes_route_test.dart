import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_router.dart';

void main() {
  test('every usual way of asking for a note gives the words to save', () {
    expect(noteToAdd('take a note that the test ran tonight'), 'the test ran tonight');
    expect(noteToAdd('add a note: functional test ran tonight'), 'functional test ran tonight');
    expect(noteToAdd('Make a note of the gate code 4411.'), 'the gate code 4411');
    expect(noteToAdd('Write this down: buy new batteries on Friday'), 'buy new batteries on Friday');
    expect(noteToAdd('write this down for me later'), isNull);
    expect(noteToAdd('note down buy feed'), 'buy feed');
    expect(noteToAdd('note that the truck needs oil'), 'the truck needs oil');
    expect(noteToAdd('add a note'), '');
    expect(noteToAdd('read my notes'), isNull);
    expect(noteToAdd('notebook prices'), isNull);
    expect(noteToAdd('what is a quasar'), isNull);
  });

  test('a search is only a search when asked for in words', () {
    expect(searchAsked('search for red barns'), isTrue);
    expect(searchAsked('look up the hex code for teal'), isTrue);
    expect(searchAsked('can you search the web for that'), isTrue);
    expect(searchAsked('what is a quasar'), isFalse);
    expect(searchAsked('what is the capital of france'), isFalse);
    expect(searchAsked('who is shakespeare'), isFalse);
    expect(searchAsked('tell me about owls'), isFalse);
    expect(searchAsked('searching is fun'), isFalse);
  });
}
