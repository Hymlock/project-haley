import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';

void main() {
  test('live facts are looked up, with the nearest place by default, never guessed', () {
    expect(JarvisIntent.liveFactQuery('What time does Walmart close?'), 'walmart hours near me');
    expect(JarvisIntent.liveFactQuery('when does the post office open tomorrow'), 'post office hours near me');
    expect(JarvisIntent.liveFactQuery('is Target open right now'), 'target hours near me');
    expect(JarvisIntent.liveFactQuery('what time does the Walmart in Denver close'), 'walmart in denver hours');
    expect(JarvisIntent.liveFactQuery('costco hours'), 'costco hours near me');
    for (final s in [
      'what time is it in London', "what's the time in Tokyo", 'what time is sunset', 'when is sunrise',
      'what time does the game start', 'how much does a gallon of milk cost', 'who won the game last night',
      'what time zone is Denver in',
    ]) {
      expect(JarvisIntent.liveFactQuery(s), isNotNull, reason: s);
      expect(JarvisIntent.fallback(s).type, JarvisIntentType.webSearch, reason: s);
    }
    for (final s in [
      'what time is it', 'is it open', 'how many hours in a week', 'how much is 15 percent of 80', 'open the door',
      'tell me a joke', 'is the flashlight on', 'what are your hours',
    ]) {
      expect(JarvisIntent.liveFactQuery(s), isNull, reason: s);
    }
  });
}
