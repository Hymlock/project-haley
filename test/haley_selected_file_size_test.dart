import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_captures.dart';
import 'package:private_agent/services/haley_file_actions.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('app and wake report the current shared file size without loading contents', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final captures = HaleyCaptures.instance;
    final api = HaleyFileActions.instance;
    final before = api.lastFile;
    addTearDown(() { captures.drop(); api.lastFile = before; });
    api.lastFile = 'Documents/unrelated.txt';
    final at = DateTime.now().millisecondsSinceEpoch;
    final requests = <Map>[];
    h.answers['haley/files.inbox/list'] = (_) => [
      {'id': 'abc123abc123', 'name': 'sample.bin', 'mime': 'application/octet-stream', 'size': 4096, 'at': at},
    ];
    h.answers['haley/files.inbox/sizeOf'] = (args) {
      requests.add(args! as Map);
      return 4096;
    };
    Future<void> askCard(String words) async {
      await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
          .take(() => h.card(words, dispatchFromHome: true));
    }
    for (final on in [h.screen, askCard]) {
      await captures.given(1);
      await on('How big is this file?');
      expect(h.spoken, contains('4 KB'));
      expect(h.asked, isEmpty);
      expect(h.trace.where((call) => call.contains('inbox/bytes') || call.endsWith('.stat')), isEmpty);
    }
    expect(requests, hasLength(2));
    expect(requests.every((args) => args['id'] == 'abc123abc123'), isTrue);
    await h.card('How big is this file?', unlocked: false);
    expect(h.spoken, contains('Unlock'));
    expect(requests, hasLength(2));

    captures.drop();
    await h.screen('How big is this file?');
    expect(h.spoken, contains('Share the file'));
    expect(h.trace.where((call) => call.endsWith('.stat')), isEmpty);
    expect(h.asked, isEmpty);
  });
}
