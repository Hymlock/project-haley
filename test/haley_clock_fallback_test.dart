import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';

void main() {
  test('the clock answers only questions about the phone\'s own time', () {
    for (final s in [
      'what time is it', 'What time is it?', "what's the time", 'what is the time right now', 'time', 'date',
      'what day is it', "what's today's date", 'what is the date today', 'haley, what time is it',
      'tell me the time', 'current time', 'what time is it now',
    ]) {
      expect(JarvisIntent.fallback(s).type, JarvisIntentType.datetime, reason: s);
    }
    for (final s in [
      'what time is it in London', 'what time is sunset', 'what time does Walmart close',
      'what date is Easter', 'what time should I leave', 'what time zone is Denver in',
      'make a song about what time it is',
    ]) {
      expect(JarvisIntent.fallback(s).type, isNot(JarvisIntentType.datetime), reason: s);
    }
  });
}
