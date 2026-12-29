import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';

/// The chat model has no tools: only a tool result may say something was done or give a
/// phone reading. Every chat path runs its reply through JarvisService.honestChatReply.
void main() {
  String honest(String reply, [String q = '']) => JarvisService.honestChatReply(reply, question: q);
  const cannot = 'I could not do that. Nothing was changed.';

  test('claimed actions are replaced', () {
    for (final r in [
      "I've opened Spotify for you.",
      'Playing your workout mix now.',
      'Your reminder has been set for 5 PM.',
      'Done! I just sent the message to Mom.',
      'Enjoy your music!',
    ]) {
      expect(honest(r), cannot, reason: r);
    }
  });

  test('claimed device states are replaced, the same as in the wake panel', () {
    for (final r in [
      'Your flashlight is now on.',
      'Wi-Fi is turned off.',
      'Bluetooth has been switched on.',
      'The alarm is set.',
      'It is now muted.',
    ]) {
      expect(honest(r), cannot, reason: r);
    }
  });

  test('a phone figure the model could not read is refused', () {
    expect(honest('You have about 32 GB free.', 'how much storage do I have'),
        'I could not read that from the phone, so I will not guess.');
    expect(honest('Your battery is at 80 percent.', 'what is my battery'),
        'I could not read that from the phone, so I will not guess.');
  });

  test('ordinary answers pass untouched', () {
    for (final r in [
      'Paris is the capital of France.',
      'A good way to sleep better is to keep the same bedtime every night.',
      'The light from the sun takes about eight minutes to reach us.',
      'I can help you write that email. What should it say?',
    ]) {
      expect(honest(r, 'tell me something'), r, reason: r);
    }
  });

  test('everyday answers that only sound like actions are kept (overnight gap pass)', () {
    for (final r in [
      'Playing guitar takes practice.', 'Opening a bank account usually needs ID.', 'Setting goals helps.',
      'Saving money is easier with automatic transfers.', 'Sending a letter costs about 70 cents.', 'Turning 30 is a milestone.',
      'I am making progress on understanding that, ask me more.', 'I have created a short list for you: apples, bread, milk.',
      "I've started thinking about it differently.", 'I just made that up, sorry.', 'I have saved you a lot of time by summarizing.',
      'Enjoy your meal!', 'Enjoy your trip to Paris!', 'They are all set to go once the paint dries.',
      "I'll text you the recipe? I can't send texts, but here it is.",
    ]) {
      expect(honest(r, 'tell me'), r, reason: r);
    }
    for (final r in ['Opening Spotify for you.', "I've set your alarm for 7.", 'The alarm is now set for 7 AM.']) {
      expect(honest(r), cannot, reason: r);
    }
  });
}
