import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';
import 'package:private_agent/services/haley_image_voice_intent.dart';

// Role-play wording: pictures, sounds and songs asked for the way people say them.
void main() {
  test('pictures asked for loosely are made', () {
    for (final p in ['Picture of a yellow kayak at sunrise, please', 'Generate a square picture of a paper boat', 'Make a pic of a little owl with a bow tie']) {
      expect(HaleyImageVoiceIntent.fromOwnerTranscript(p), isA<GenerateLocalImage>(), reason: p);
    }
    expect(HaleyImageVoiceIntent.fromOwnerTranscript('picture of my dog in my gallery'), isNull);
  });
  test('sounds and songs asked for loosely are made', () {
    final song = HaleyAudioVoiceIntent.fromOwnerTranscript('Write me a little jazzy song, nothing with lyrics');
    expect(song, isA<GenerateLocalSong>());
    expect((song as GenerateLocalSong).instrumental, isTrue);
    expect(HaleyAudioVoiceIntent.fromOwnerTranscript('Make a sound like rain hitting a tin roof'), isA<GenerateLocalAudio>());
    final waves = HaleyAudioVoiceIntent.fromOwnerTranscript('Give me five seconds of ocean waves');
    expect((waves as GenerateLocalAudio).seconds, 5);
    expect(HaleyAudioVoiceIntent.fromOwnerTranscript('write me a letter to my landlord'), isNull);
  });
}
