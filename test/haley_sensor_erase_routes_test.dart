import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_ask.dart';
import 'package:private_agent/services/haley_questions.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('app and wake only erase the selected sensor after a fresh direct yes', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final erases = <Map>[];
    h.answers['haley/sensor_record.restartSensorReading'] = (args) {
      erases.add(args! as Map);
      return 'erased';
    };
    h.answers['com.local.haley/device_facts.answer'] = (_) => null;
    addTearDown(HaleyQuestions.instance.clear);

    Future<void> screen(String words) async { await h.screen(words, fresh: false); }
    Future<void> card(String words) async {
      await HaleyAsk.nativeCard(words, source: AskSource.ownerTyped, locked: false, nativeTurnId: null)
          .take(() => h.card(words, fresh: false, dispatchFromHome: true));
    }

    const request = 'restart Light and erase its history';
    for (final on in [screen, card]) {
      erases.clear();
      HaleyQuestions.instance.clear();

      await on(request);
      expect(h.spoken, contains('permanently erase'));
      await on("yes, don't ask again");
      expect(erases, isEmpty);
      expect(h.spoken, contains('Nothing was erased'));

      await on(request);
      expect(h.spoken, contains('permanently erase'));
      // This private early command also has to dismiss the pending sensor confirmation.
      await on("What's my IP address?");
      expect(HaleyQuestions.instance.current?.owner, isNot('sensors'));
      await on('yes');
      expect(erases, isEmpty);

      await on(request);
      expect(h.spoken, contains('permanently erase'));
      await on('yes');
      expect(erases.single, {'key': 'light_lux', 'source': '', 'erase': true});
    }
  });
}
