import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_card_modes.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/haley_standard_commands.dart';
import 'package:private_agent/services/personality_service.dart';

/// Requests that a word inside them used to send the wrong way (the 620 requests compared on her
/// screen and the card, Dec 12).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an order inside a request for later is not done now', () {
    for (final said in [
      'when I get home turn on the lights', 'when my battery is low turn on battery saver', 'every morning at 7 read me the news',
      'make a workflow that saves my screenshots', 'whenever Sam texts me read it out', 'please create a routine that mutes my phone',
      'if it rains tomorrow remind me to take an umbrella', 'when I do the dishes play some jazz', 'when I get home can you turn on the lights',
    ]) {
      expect(JarvisIntent.forLater(said), isTrue, reason: said);
      expect(JarvisIntent.fallback(said).type, JarvisIntentType.chat, reason: said);
    }
    for (final said in [
      'when should I leave for work', 'when is my next meeting', "when's the next game", 'what time is it', 'mute', 'turn on the lights',
      'make a picture of a cat', 'run my morning routine', 'when does the store open',
      'when you read back a message, do you send it too?', 'if I turn on battery saver will it stop my alarms', 'when I say stop do you stop listening',
    ]) {
      expect(JarvisIntent.forLater(said), isFalse, reason: said);
    }
  });

  test('one word is not the whole request', () {
    String? cmd(String said) => JarvisIntent.fallback(said).systemCommand;
    expect(cmd('mute'), 'mute');
    expect(cmd('silence my phone please'), 'mute');
    expect(cmd('mute the call'), isNull);
    expect(cmd('turn on flip to silence'), isNull);
    expect(cmd('take a screenshot'), 'screenshot');
    expect(cmd('screenshot of this please'), 'screenshot');
    expect(cmd('where do my screenshots go'), isNull);
  });

  test('what is missing is said, and parking is not a fact for the memory', () {
    expect(HaleyMessageRoute.missing('reply saying sounds good'), contains("haven't read you a message"));
    expect(HaleyMessageRoute.missing('send an email to Bob about the meeting'), contains('full email address'));
    expect(HaleyMessageRoute.missing('read my messages'), isNull);
    for (final said in ['remember where I parked', 'remember I parked on level 3', 'I parked next to the blue door']) {
      expect(HaleyStandardCommands.parks(said), isTrue, reason: said);
    }
    expect(HaleyStandardCommands.parks('remember my car is blue'), isFalse);
    expect(HaleyStandardCommands.parks('remember I parked the idea on Monday'), isFalse);
    expect(HaleyCardModes.wants('start my workout routine'), isTrue);
    expect(HaleyCardModes.wants('run my morning routine'), isFalse);
  });

  test('who made you is one true line on both', () {
    expect(PersonalityService.asksWhoMadeMe('Who made you?'), isTrue);
    expect(PersonalityService.asksWhoMadeMe('who made you so angry'), isFalse);
    expect(worksWithoutScreen, contains('who_made_me'));
  });
}
