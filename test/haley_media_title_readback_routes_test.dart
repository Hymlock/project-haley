import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('app and wake wait for a matching media title before saying it plays', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var title = 'Dunes at Twilight';
    final requests = <Map>[];
    h.answers['haley/media.playFromSearch'] = (args) {
      requests.add(args! as Map);
      return {'status': 'OK', 'package': 'com.spotify.music'};
    };
    h.answers['haley/media.state'] = (_) => {
      'status': 'OK',
      'sessions': [
        {'package': 'com.spotify.music', 'app': 'Spotify', 'state': 'playing',
          'title': title, 'artist': 'Example Artist'},
      ],
    };
    for (final on in [h.screen, h.card]) {
      title = 'Dunes at Twilight';
      await on('Play Dune on Spotify');
      expect(h.spoken, contains('I asked Spotify to play dune'));
      expect(h.spoken, contains('cannot confirm'));
      expect(h.spoken, isNot(startsWith('Playing')));
      title = 'Dune';
      await on('Play Dune on Spotify');
      expect(h.spoken, 'Playing Dune by Example Artist on Spotify.');
    }
    expect(requests, hasLength(4), reason: 'one handoff per direct owner request');
    expect(requests.every((r) => r['package'] == 'com.spotify.music' && r['query'] == 'dune'), isTrue);
  });
}
