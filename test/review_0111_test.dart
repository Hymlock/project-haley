import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_companion_commands.dart';
import 'package:private_agent/services/haley_polite.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/haley_sensor_fall.dart';

void main() {
  test('polite words come off in one place', () {
    expect(HaleyPolite.strip('can you please call mom'), 'call mom');
    expect(HaleyPolite.strip('would you call mom for me'), 'call mom');
    expect(HaleyPolite.strip('please skip this song thanks'), 'skip this song');
    expect(HaleyPolite.strip('would you like to hear a joke'), 'would you like to hear a joke');
  });

  test('yes, no and backing out as people say them', () {
    for (final w in ['alright', 'that works', 'yes, I\'m sure']) {
      expect(HaleyReply.isYes(w), isTrue, reason: w);
    }
    for (final w in ['actually, never mind', 'I changed my mind', 'wait', 'scratch that', 'hold on', 'I don\'t think so', 'actually no']) {
      expect(HaleyReply.isNo(w), isTrue, reason: w);
    }
    expect(HaleyReply.read('yes and play some music'), isNull);
    expect(HaleyReply.read('cancel my alarm'), isNull);
    expect(HaleyReply.read('actually, send it', verbs: const {'send'}), isNot(HaleyReply.no));
    expect(HaleyReply.read('wait, do it'), isNot(HaleyReply.no));
    expect(HaleyReply.read('not today', holdOff: false), isNull, reason: 'may be the words of a message');
    expect(HaleyReply.read('I changed my mind', holdOff: false), HaleyReply.no);
  });

  test('fall check answers', () {
    for (final w in ['yeah', "I'm good", 'false alarm', "don't send it", 'no, I\'m fine', 'I just dropped my phone', 'yes']) {
      expect(HaleySensorFall.response(w), isTrue, reason: w);
    }
    for (final w in ['no', 'help', "I'm not okay", 'I fell', 'I need help']) {
      expect(HaleySensorFall.response(w), isFalse, reason: w);
    }
    expect(HaleySensorFall.response('what time is it'), isNull);
    expect(HaleySensorFall.response('stop'), isNull, reason: 'the wake panel calls the check off for stop words');
  });

  test('questions about a feature are talk, orders still act', () {
    for (final w in ['what is code black', 'how do I turn off code black', 'why is my neighbor louder at night',
        'how do I turn on the smart light in my car', "don't turn the volume up"]) {
      expect(JarvisIntent.fallback(w).type, JarvisIntentType.chat, reason: w);
    }
    expect(JarvisIntent.fallback('activate code black').type, JarvisIntentType.codeBlack);
    expect(JarvisIntent.fallback('volume up').type, JarvisIntentType.system);
    expect(JarvisIntent.fallback('what is this').type, isNot(JarvisIntentType.chat));
    expect(JarvisIntent.fallback('what is on my screen').type, isNot(JarvisIntentType.chat));
  });

  test('a number said digit by digit', () {
    expect(HaleyCompanionCommands.spokenDigits('nine one one'), '911');
    expect(HaleyCompanionCommands.spokenDigits('mom'), isNull);
  });

  test('thinking sections are never part of the answer', () {
    expect(ThinkingFilter.strip('<think>plan</think>Hello.'), 'Hello.');
    final f = ThinkingFilter();
    final out = ['<thi', 'nk>step one', ' step two</th', 'ink>\n', 'It is ', 'sunny.'].map(f.feed).join();
    expect(out, 'It is sunny.');
  });

  test('a "don\'t" is talk only when it negates the request itself', () {
    for (final w in ["turn off wifi, I don't need it", 'volume up because I never hear her',
        "turn the volume up so I don't miss it", 'volume up please, I do not hear a thing']) {
      expect(JarvisIntent.fallback(w).type, isNot(JarvisIntentType.chat), reason: w);
    }
    for (final w in ["don't turn the volume up", 'please never turn the volume up', 'do not activate code black',
        "Haley, don't turn on code black", "no, don't turn the volume up", 'Okay Haley, never activate code black',
        "I don't want code black"]) {
      expect(JarvisIntent.fallback(w).type, JarvisIntentType.chat, reason: w);
    }
  });

  test('words held back as a possible tag are said when the answer ends', () {
    final f = ThinkingFilter();
    expect(['Use x ', '<'].map(f.feed).join() + f.finish(), 'Use x <');
    final g = ThinkingFilter();
    expect(['a <th'].map(g.feed).join() + g.finish(), 'a <th');
    final h = ThinkingFilter();
    expect(['<think>never said'].map(h.feed).join() + h.finish(), '');
  });
}
