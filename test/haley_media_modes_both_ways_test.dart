import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('repeat one and repeat the album reach the same guarded player route from app and wake', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final requests = <Object?>[];
    var receipt = 'MODE_UNKNOWN';
    h.answers['haley/media.button'] = (args) {
      requests.add(args);
      return {'status': receipt, 'app': 'Test Player', 'label': 'Enable repeat all'};
    };
    h.installHandlers();
    await h.screen('repeat this song');
    expect(h.spoken, contains('left playback unchanged'));
    expect(requests.single, {'name': 'repeat_one', 'on': true});
    requests.clear();
    receipt = 'OK';
    await h.card('repeat the album');
    expect(h.spoken, contains('hasn’t confirmed'));
    expect(requests.single, {'name': 'repeat_all', 'on': true});
    expect(h.trace.where((action) => action == 'haley/media.control' || action == 'haley/media.mediaKey'), isEmpty);
  });
  test('mode change is only confirmed from the same-player readback receipt', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    var reads = 0, writes = 0, confirms = true;
    h.answers['haley/media.button'] = (_) {
      writes++;
      return {'status': 'OK', 'app': 'Test Player', 'label': 'Set repeat one', 'receipt': 'same-player'};
    };
    h.answers['haley/media.buttonState'] = (args) {
      expect(args, {'receipt': 'same-player'});
      reads++;
      return {'status': confirms ? 'VERIFIED' : 'PLAYER_CHANGED'};
    };
    h.installHandlers();
    await h.screen('repeat this song');
    expect(h.spoken, contains('Repeat one is on in Test Player'));
    expect(writes, 1);
    expect(reads, 1);
    confirms = false;
    await h.card('repeat this song');
    expect(h.spoken, contains('hasn’t confirmed'));
    expect(writes, 2, reason: 'unknown outcome is not retried');
    expect(reads, 2);
  });

}
