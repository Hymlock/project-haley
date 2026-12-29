import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test('reply speed does not take document reader or other app playback commands', () {
    for (final s in ['Speak slower.', 'talk faster', 'speak at normal speed']) {
      expect(HaleyAppControl.match(s), isA<SetVoicePace>());
    }
    for (final s in ['read slower', 'play the song faster', 'speak slower and call Dad']) {
      expect(HaleyAppControl.match(s), isNot(isA<SetVoicePace>()));
    }
  });

  test('app and wake change only the bounded native on-device reply pace', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final directions = <Object?>[];
    h.answers['haley/app_control.setVoicePace'] = (args) {
      directions.add((args as Map)['direction']);
      return switch (directions.last) {'slower' => 90, 'faster' => 100, _ => null};
    };
    await h.screen('Speak slower.');
    expect(h.spoken, 'My on-device replies are set to 90 percent of normal speed.');
    await h.card('talk faster');
    expect(h.spoken, 'My on-device replies are set to normal speed.');
    await h.card('speak slower', unlocked: false);
    expect(directions, ['slower', 'faster']);
    await h.screen('speak at normal speed');
    expect(h.spoken, contains('could not change'));
  });
}
