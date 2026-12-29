import 'dart:io';

import 'package:private_agent/services/haley_voice_reply_profile.dart';

void check(bool ok, String description) {
  if (!ok) throw StateError(description);
}

void main() {
  check(
    haleyVoiceIdentityReply("What's your name?") ==
        "I'm Haley, your on-device assistant.",
    'wrong name',
  );
  check(
    haleyVoiceIdentityReply('   WHO  ARE YOU?! ')?.contains('Haley') == true,
    'speech punctuation or case excluded',
  );
  check(
    haleyVoiceIdentityReply('Are you Jarvis?')?.contains('Haley') == true,
    'legacy identity leaked',
  );
  check(
    haleyVoiceIdentityReply('Who are you to say that?') == null,
    'ordinary conversation intercepted',
  );
  check(
    haleyVoiceIdentityReply('What is two plus two?') == null,
    'ordinary performance query intercepted',
  );
  check(
    haleyOfflineVoicePrompt.contains('Haley') &&
        !haleyOfflineVoicePrompt.toLowerCase().contains('jarvis'),
    'embedded prompt identity conflict',
  );
  stdout.writeln('PASS six focused Haley voice profile checks');
}
