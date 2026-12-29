import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';
import 'package:private_agent/services/haley_home_voice.dart';
import 'package:private_agent/services/haley_document_tools.dart';

void main() {
  test('a picture is a picture however it is asked for', () {
    for (final said in [
      'Give me a picture of a unicorn',
      'Give me a picture of a unicorn, please.',
      'Hey Haley, get me an image of a red barn',
      'I want a picture of a unicorn',
      "I'd like to see a drawing of a castle",
      'Can you make me a picture of a cow',
      'show us another picture of a cow',
    ]) {
      expect(HaleyImageVoiceIntent.fromOwnerTranscript(said), isA<GenerateLocalImage>(), reason: said);
    }
    for (final said in ['give me a minute', 'I want a sandwich', 'get me the picture number 3', 'show me picture 3']) {
      expect(HaleyImageVoiceIntent.fromOwnerTranscript(said), isNot(isA<GenerateLocalImage>()), reason: said);
    }
  });

  test('a sound is a sound however it is asked for', () {
    expect(HaleyAudioVoiceIntent.fromOwnerTranscript('give me a sound of rain on a tin roof'), isNotNull);
    expect(HaleyAudioVoiceIntent.fromOwnerTranscript('I want a clip of a door creaking'), isNotNull);
    expect(HaleyAudioVoiceIntent.fromOwnerTranscript('give me a minute'), isNull);
    for (final said in ['play a door knock sound effect', 'Make a door knock sound effect.', 'play the rain sound', 'create some thunder noises']) {
      expect(HaleyAudioVoiceIntent.fromOwnerTranscript(said), isA<GenerateLocalAudio>(), reason: said);
      expect(HaleyHomeVoice.parse(said), isNull, reason: said);
    }
    expect(HaleyHomeVoice.parse('play the living room speaker'), isNotNull);
    expect(HaleyDocumentTools.newDocumentGoal('make a door knock sound effect'), isFalse);
  });
}
