// What went wrong on the owner's phone on Dec 14, in the words they used.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_listening_order.dart';
import 'package:private_agent/services/haley_router.dart';
import 'package:private_agent/services/haley_screen_only.dart';
import 'package:private_agent/services/haley_sensor_record.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/memory_backend.dart';
import 'package:private_agent/services/owner_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const me = JarvisTurnOrigin.ownerTyped;

  test('a name told in any of these ways is a thing to remember', () {
    for (final s in [
      'my name is Ann Example. Commit it to memory.', "My name's Ann Example, remember that", 'I am called Ann Example', 'You can call me Ann Example',
      'commit to memory that my name is Ann Example', 'Haley, my name is Ann Example', 'remember my name is Ann Example',
    ]) {
      expect(OwnerMemory.plain(s), 'remember my name is Ann Example', reason: s);
      expect(OwnerMemory.commandOf(s), MemoryCommand.write, reason: s);
    }
    expect(OwnerMemory.plain('my car is blue, save that to your memory'), 'remember my car is blue');
    // The whole fact with "the" is saved without a chat model too; a bare request is not a fact.
    expect(OwnerMemory.commandOf('remember that the test plant is blue'), MemoryCommand.write);
    expect(OwnerMemory.commandOf('Remember the test plant is blue'), MemoryCommand.write);
    expect(OwnerMemory.commandOf('remember the test plant'), MemoryCommand.none);
    for (final s in ['What\'s my name', 'do you remember my name', 'Call my name from your memory', 'I just gave you my name, committed to memory', 'tell me my name', 'who am I']) {
      expect(OwnerMemory.askedSubject(s), 'name', reason: s);
    }
    for (final s in ['my name is on the list', 'what is my name in Spanish and how do I say it', 'call my mom', 'remember the milk', 'my name is not important', 'save this to my notes']) {
      expect(OwnerMemory.plain(s).startsWith('remember my name'), isFalse, reason: s);
      expect(OwnerMemory.askedSubject(s), isNot('name'), reason: s);
    }
  });

  test('she asks for a name she does not know, and the next words are it', () async {
    JarvisMemoryGate.resetNameForTest();
    final gate = JarvisMemoryGate(await OwnerMemory.openBackend(FakeMemoryBackend()));
    Future<String?> say(String s) async {
      final r = await gate.intercept(s, me);
      if (r?.readBackId != null) gate.readBackShown(r!.readBackId!);
      return r?.text;
    }

    expect(await say('What\'s my name'), JarvisMemoryGate.unknownName);
    expect(await say('Pull up my sensors'), isNull); // not a name
    expect(await say('Ann Example'), isNull); // she is no longer asking
    for (final s in ['volume up', 'lights off', 'next song']) {
      JarvisMemoryGate.askedName();
      expect(await say(s), isNull, reason: s);
    }
    for (final s in ['do you remember that', "I can't remember that", "don't forget to call mom at 5", 'my car is blue, do you remember that']) {
      expect(await say(s), isNull, reason: s);
    }
    expect(OwnerMemory.commandOf('my car is blue, remember that'), MemoryCommand.write);
    expect(OwnerMemory.commandOf('my car is blue commit it to memory'), MemoryCommand.write);
    expect(await say('Let me type my name in for you'), JarvisMemoryGate.askName);
    expect(await say('Ann Example'), contains('your name is Ann Example'));
    expect(await say('yes'), isNot(contains('Nothing')));
    expect(await say('Do you remember my name'), contains('Ann Example'));
    expect(await say('my name is Ann Example. Commit it to memory.'), contains('saved already'));
    expect(await say('My name is'), JarvisMemoryGate.askName);
    expect(await say('stop'), isNull);
  });

  test('a note for somebody is a note', () {
    expect(noteToAdd('This is a note for Claude it looks like my step sensor is keeping track of my vehicle as well.'),
        'For Claude: it looks like my step sensor is keeping track of my vehicle as well');
    expect(noteToAdd('leave a note for my wife: the keys are under the mat'), 'For my wife: the keys are under the mat');
    expect(noteToAdd('take a note that the gate code changed'), 'the gate code changed');
    expect(noteToAdd('take a note to buy more milk today'), isNot(startsWith('For')));
    expect(noteToAdd('read the note for Claude'), isNull);
  });

  test('done is done, however it is said', () {
    for (final s in ["Take it that'll be all.", "That'll be all", "okay I think that's all for now", "no that's everything thank you", "I'm done for now", "that's it, thanks"]) {
      expect(HaleyListeningOrder.endsConversation(s, studioRecording: false), isTrue, reason: s);
      expect(HaleyListeningOrder.forScreen(s), HaleyListeningOrder.standDown, reason: s);
    }
    for (final s in ["that's it", "that's good", "is that all", "I'm good at chess", "that's all I know about him", "I'm all alone", "this is everything I wrote"]) {
      expect(HaleyListeningOrder.finished(s), isFalse, reason: s);
    }
  });

  test('this page, and what she has noticed', () {
    expect(HaleyScreenOnly.wantsScreenSummary('Tell me about this page'), isTrue);
    expect(HaleyScreenOnly.wantsScreenSummary('tell me about this page of history'), isFalse);
    expect(HaleySensorRecord.instance.wants('What have you noticed'), isTrue);
    expect(HaleySensorRecord.instance.wants('what have you noticed about my spelling'), isFalse);
  });
}
