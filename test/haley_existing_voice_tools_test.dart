import 'package:flutter_test/flutter_test.dart';
import '../lib/services/haley_existing_voice_tools.dart';

void main() {
  test('routes the voice example through exactly one local lookup', () {
    var calls = 0;
    final reply = haleyExistingVoiceToolReply(
      '  WHAT   time is it?! ',
      currentDateTime: () {
        calls++;
        return 'Friday at 7:20 AM';
      },
    );
    expect(reply, 'It is Friday at 7:20 AM.');
    expect(calls, 1);
  });
  test('looks up a date with the real Jarvis local source', () {
    expect(
      haleyExistingVoiceToolReply('What’s today’s date?'),
      startsWith('It is '),
    );
  });
  test('ignores reminders and scheduling', () {
    for (final input in ['Set an alarm', 'What time is my meeting?']) {
      expect(
        haleyExistingVoiceToolReply(
          input,
          currentDateTime: () => throw StateError('unexpected lookup'),
        ),
        isNull,
      );
    }
  });
}
