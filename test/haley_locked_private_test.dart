import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

// From the lock screen the card asks only "is this private?". Every request that reads the owner's
// own things gets the one unlock line and waits for the unlock; none goes to the chat model (phone
// check, Dec 30: "when is my next payday" was answered by the model while locked).
void main() {
  test('private reads wait for the unlock', () {
    for (final q in ['when is my next payday', 'tell me when my next payday is on my calendar', 'when will my next payday be',
        "what's on my calendar tomorrow", 'when is my dentist appointment', 'what is on my shopping list', 'read my notes',
        'what do I have today']) {
      expect(HaleyHeadlessTurn.lockedPrivateForTest(q), isTrue, reason: q);
    }
  });

  test('questions about the world still go on', () {
    for (final q in ['what time is it', 'tell me a story about the moon landing', 'when is sunset', 'when did the moon landing happen',
        'what is the capital of france', 'explain how a rainbow forms']) {
      expect(HaleyHeadlessTurn.lockedPrivateForTest(q), isFalse, reason: q);
    }
  });
}
