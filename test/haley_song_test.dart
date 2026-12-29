import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_audio_voice_adapter.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';

GenerateLocalSong song(String t) {
  final i = HaleyAudioVoiceIntent.fromOwnerTranscript(t);
  expect(i, isA<GenerateLocalSong>(), reason: t);
  return i as GenerateLocalSong;
}

void main() {
  group('song requests', () {
    test('explicit singing lets the planner write words; plain songs are instrumental', () {
      final a = song('Hey Haley, sing me a song about my cat');
      expect(a.caption, 'a song about my cat');
      expect(a.lyrics, '');
      expect(a.seconds, 60);
      final b = song('make a two minute country song about trucks');
      expect(b.caption, 'a country song about trucks');
      expect(b.seconds, 120);
      expect(a.instrumental, isFalse);
      expect(b.instrumental, isTrue);
    });

    test('music, beats and "no vocals" are instrumental', () {
      final a = song('make thirty seconds of calm piano music');
      expect(a.caption, 'calm piano music');
      expect(a.seconds, 30);
      expect(a.instrumental, isTrue);
      expect(song('make a lo-fi beat').instrumental, isTrue);
      final c = song('compose a happy song with no vocals');
      expect(c.instrumental, isTrue);
      expect(c.caption, 'a happy song');
    });

    test('the owner\'s own words are sung as given', () {
      final a = song('make a rock song with the lyrics: we are the night, we never sleep');
      expect(a.caption, 'a rock song');
      expect(a.lyrics, 'we are the night, we never sleep');
    });

    test('lengths outside 10 seconds to 4 minutes are clamped and remembered', () {
      final a = song('make a ten minute ambient track');
      expect(a.seconds, 240);
      expect(a.askedSeconds, 600);
      expect(song('make a 5 second jingle').seconds, 10);
    });

    test('short sounds, lists and other requests are not songs', () {
      expect(HaleyAudioVoiceIntent.fromOwnerTranscript('make a sound of rain for 5 seconds'), isA<GenerateLocalAudio>());
      for (final t in [
        'make a playlist of my songs',
        'record a voice note',
        'play a song',
        'what song is playing',
        'next song',
        'make a song and then send it to mom',
        'make a note to buy milk',
      ]) {
        expect(HaleyAudioVoiceIntent.fromOwnerTranscript(t), isNot(isA<GenerateLocalSong>()), reason: t);
      }
    });
  });

  group('song adapter', () {
    late List<String> calls;
    late Map<String, Object?> ready;
    late Object? result;

    HaleyAudioVoiceAdapter adapter() => HaleyAudioVoiceAdapter(call: (m, [a]) async {
          calls.add(a == null ? m : '$m $a');
          if (m == 'songAvailable') return ready;
          if (m == 'song') {
            if (result is PlatformException) throw result as PlatformException;
            return result;
          }
          return null;
        });

    setUp(() {
      calls = [];
      ready = {'engine': true, 'models': true, 'missing': ''};
      result = {'id': 'g1', 'version': 'a' * 64};
    });

    test('a ready phone makes the song and opens the review', () async {
      final out = await adapter().song(song('make a two minute country song about trucks'));
      expect(out, isA<PresentAudioReview>());
      expect(out.spoken, 'Your 2 minute instrumental is ready. Opening it for your review.');
      expect(calls.last, contains('lyrics: [Instrumental]'));
      expect(calls.last, contains('caption: a country song about trucks'));
      expect(calls.last, contains('seconds: 120'));
      final inst = await adapter().song(song('make a ten minute ambient track'));
      expect(inst.spoken, contains('Four minutes is the longest'));
      expect(inst.spoken, contains('4 minute instrumental'));
    });

    test('missing engine or models are said plainly and nothing runs', () async {
      ready = {'engine': true, 'models': false, 'missing': 'vae-BF16.gguf'};
      final out = await adapter().song(song('sing me a song about rain'));
      expect(out, isA<AudioTurnDenied>());
      expect(out.spoken, contains('song models are not complete'));
      expect(calls.where((c) => c.startsWith('song ')), isEmpty);
      ready = {'engine': false};
      expect((await adapter().song(song('sing me a song about rain'))).spoken, contains('not included'));
    });

    test('unsupported app ABI and missing weights offer different next steps', () async {
      ready = {'engine': false, 'unsupported': true};
      final unsupported = await adapter().song(song('sing me a song'));
      expect(unsupported.spoken, contains('cannot make songs on this phone'));
      expect(unsupported.spoken, contains('choose one under Songs'));
      expect(calls, ['songAvailable']);
      calls.clear();
      ready = {'engine': true, 'models': false, 'missing': ''};
      final missing = await adapter().song(song('sing me a song'));
      expect(missing.spoken, contains('Choose an ACE-Step option under Songs'));
      expect(missing.spoken, isNot(contains('7 gigabytes')));
      expect(calls, ['songAvailable']);
    });

    test('a busy engine or a failure is honest', () async {
      result = PlatformException(code: 'BUSY');
      expect((await adapter().song(song('sing me a song'))).spoken, contains('still being made'));
      result = null;
      expect((await adapter().song(song('sing me a song'))).spoken, contains('could not be made'));
    });
  });
}
