import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_foreground_media.dart';

void main() {
  test(
    'only an explicit play or YouTube watch is sent to the media fallback',
    () {
      for (final text in [
        'play the news',
        'how do I play music louder',
        'what is trending on YouTube?',
        'write a song about birds',
      ]) {
        expect(HaleyForegroundMedia.read(text), isNull, reason: text);
      }
      expect(
        HaleyForegroundMedia.read('please play the song Red Train')?.query,
        'Red Train',
      );
      expect(
        HaleyForegroundMedia.read('watch Blue Planet on YouTube')?.query,
        'Blue Planet',
      );
    },
  );

  test(
    'an absent or invalid result opens only a search, never claims playback',
    () async {
      for (final id in [null, '<not a video id>']) {
        final opened = <Uri>[];
        final result = await HaleyForegroundMedia.read('play Red Train')!
            .answer(
              onlineAllowed: () => true,
              stillActive: () => true,
              findVideo: (_) async => id,
              open: (uri) async {
                opened.add(uri);
                return true;
              },
            );
        expect(opened, [
          Uri.https('www.youtube.com', '/results', {
            'search_query': 'Red Train',
          }),
        ]);
        expect(result.opened, true);
        expect(result.spoken, contains('Choose the one'));
      }
    },
  );

  test(
    'an exact result uses its own id, and unknown launch is not retried',
    () async {
      final opened = <Uri>[];
      final result = await HaleyForegroundMedia.read('play Red Train')!.answer(
        onlineAllowed: () => true,
        stillActive: () => true,
        findVideo: (_) async => 'aBc_0123-Vx',
        open: (uri) async {
          opened.add(uri);
          return false;
        },
      );
      expect(opened, [
        Uri.https('www.youtube.com', '/watch', {'v': 'aBc_0123-Vx'}),
      ]);
      expect(result.opened, false);
      expect(result.spoken, contains('could not verify'));
    },
  );

  test('offline and a late Stop cannot start a new browser action', () async {
    final route = HaleyForegroundMedia.read('play Red Train')!;
    final offline = await route.answer(
      onlineAllowed: () => false,
      stillActive: () => true,
      findVideo: (_) async {
        fail('No offline search');
      },
      open: (_) async {
        fail('No offline browser');
      },
    );
    expect(offline.opened, false);
    final ready = Completer<String?>();
    var active = true;
    final pending = route.answer(
      onlineAllowed: () => true,
      stillActive: () => active,
      findVideo: (_) => ready.future,
      open: (_) async {
        fail('Do not open after Stop');
      },
    );
    active = false;
    ready.complete('aBc_0123-Vx');
    expect((await pending).opened, false);
  });
}
