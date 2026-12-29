import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_audio_voice_intent.dart';
import 'package:private_agent/services/haley_lyria.dart';

void main() {
  test('song wording alone does not ask for lyrics', () {
    for (final words in [
      'make a song about my cat',
      'make a quiet ballad',
      'make a pop anthem',
      'compose me a one minute soundtrack',
    ]) {
      expect(parseSong(words)?.instrumental, isTrue, reason: words);
    }
  });

  test('explicit singing and supplied lyrics still request vocals', () {
    expect(parseSong('sing me a song about my cat')?.lyrics, '');
    expect(parseSong('make a song with vocals')?.instrumental, isFalse);
    expect(
      parseSong('make a song with the words: Hello, world')?.lyrics,
      'Hello, world',
    );
    expect(
      parseSong(
        'make an instrumental song with the words: Hello',
      )?.instrumental,
      isTrue,
    );
  });

  test(
    'spoken intent reaches the Lyria request without changing vocal intent',
    () async {
      final requests = <String>[];
      final client = MockClient((req) async {
        requests.add(jsonDecode(req.body)['input'] as String);
        return http.Response('', 403);
      });
      for (final words in [
        'make a song about my cat',
        'sing me a song about my cat',
        'make a song with the words: Hello',
      ]) {
        final song = parseSong(words)!;
        await HaleyLyria.make(
          client,
          key: 'synthetic',
          caption: song.caption,
          lyrics: song.lyrics,
          seconds: song.seconds,
          stillAllowed: () async => true,
        );
      }
      expect(requests[0], startsWith('Instrumental only, no vocals.'));
      expect(requests[0], isNot(contains('[Instrumental]')));
      expect(requests[1], startsWith('Write and sing original lyrics.'));
      expect(requests[2], endsWith('Lyrics:\nHello'));
    },
  );
}
