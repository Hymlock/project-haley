import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

void main() {
  test('a job no tool took is told apart from talk', () {
    for (final job in ["give me Brenda's phone number", "what is Brenda's number", 'bring up my email', 'find the budget in my drive', 'cancel the timer', 'open my calendar']) {
      expect(HaleyHeadlessTurn.isJob(job), isTrue, reason: job);
    }
    for (final talk in ['why is the sky blue', 'what is the capital of australia', 'tell me a joke', 'how do heat pumps work', 'what is a good way to find a job']) {
      expect(HaleyHeadlessTurn.isJob(talk), isFalse, reason: talk);
    }
  });
}
