import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/haley_unclear_voice.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('only complete orphaned voice fragments match the repair', () {
    for (final words in ['Absolutely be able to detect.', 'I was going to...', 'Maybe be able to hear']) {
      expect(HaleyUnclearVoice.matches(words), isTrue, reason: words);
    }
    for (final words in ['Can you detect motion?', 'Detect a sound', 'Absolutely', 'Stop',
        'Should I be able to detect movement?', 'I was going to ask for directions']) {
      expect(HaleyUnclearVoice.matches(words), isFalse, reason: words);
    }
  });

  test('app wake voice asks briefly and never enters the chat model', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    await JarvisService.instance.processCommand('Absolutely be able to detect',
        origin: JarvisTurnOrigin.ownerVoice, localWake: true);
    expect(JarvisService.instance.lastJarvisSpeech, HaleyUnclearVoice.reply);
    expect(h.asked, isEmpty);
    expect(h.trace.where((c) => c.contains('embedded_chat.chat')), isEmpty);
  });
}
