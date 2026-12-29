import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_headless_turn.dart';

import 'support/haley_both_ways.dart';

// Owner, Dec 13: Wi-Fi and Bluetooth by voice "should work. While locked as well."
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('Wi-Fi and Bluetooth are switched with the phone locked', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    HaleyHeadlessTurn.cardUnlocked = false;
    var shell = true, wifi = '1', bluetooth = '0';
    h.answers['haley/adb.run'] = (a) {
      final c = '${(a as Map)['command']}';
      if (!shell) return null;
      if (c.contains('set-wifi-enabled')) wifi = c.contains('-enabled enabled') ? '1' : '0';
      if (c.contains('bluetooth_manager')) bluetooth = c.contains('enable') ? '1' : '0';
      final out = c.contains('HALEY_READY') ? 'HALEY_READY' : c.contains('wifi_on') ? wifi : c.contains('bluetooth_on') ? bluetooth : '';
      return out;
    };
    h.answers['haley/adb.connect'] = (_) => shell;
    final card = HaleyHeadlessTurn(now: () => '9:00 AM', jobs: () async => null, deviceFacts: (m, [a]) async => null,
        images: (m, [a]) async => null, audio: (m, [a]) async => null, announce: (_) {});
    Future<Object?> say(String w) async => (await card.lockedControls(w))?['spoken'];
    var pending = true;
    h.answers['haley/sensor_record.fallOk'] = (_) {
      final stopped = pending;
      pending = false;
      return stopped;
    };
    expect(await say('book'), isNull);
    expect(pending, isTrue);
    expect(await say("I'm okay"), contains('cancelled'));
    expect(pending, isFalse);
    expect(await say('okay'), isNull);
    expect(await say('turn off wifi'), 'Wi-Fi is off.');
    expect(wifi, '0');
    expect(await say('turn on bluetooth and turn on my wi-fi'), 'Bluetooth is on. Wi-Fi is on.');
    expect((wifi, bluetooth), ('1', '1'));
    for (final other in ['turn on airplane mode', 'turn off wifi and read my messages']) {
      expect(await say(other), isNull, reason: other);
    }
    expect(wifi, '1');
    shell = false;
    expect(await say('turn off wifi'), contains('Unlock your phone'));
  });
}
