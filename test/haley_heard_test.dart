import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_heard.dart';

void main() {
  test('fixes common mishearings of commands', () {
    const cases = {
      'hey haley open the camra': 'open the camera',
      'haley take a pitcher': 'take a picture',
      'set a timmer for 5 minutes': 'set a timer for 5 minutes',
      'whats the whether': 'whats the weather',
      'opened settings': 'open settings',
      'halo open spotify': 'open spotify',
      'okay play music': 'play music',
      'take picture': 'take a picture',
      'turn on the flash lite': 'turn on the flashlight',
      'play sum music': 'play some music',
      'open you tube': 'open youtube',
      'reed my messages': 'read my messages',
      'good by haley': 'goodbye haley',
      'called mom': 'call mom',
      'um set a timer for ten minutes': 'set a timer for ten minutes',
      'open the calender': 'open the calendar',
    };
    cases.forEach((said, meant) => expect(HaleyHeard.normalize(said), meant, reason: said));
  });

  test('leaves content and ordinary words alone', () {
    expect(HaleyHeard.normalize('Remember my locker code is camra 4412'), 'Remember my locker code is camra 4412');
    expect(HaleyHeard.normalize('text Sam the whether is fine'), 'text Sam the whether is fine');
    expect(HaleyHeard.normalize('open my photos'), 'open my photos');
    expect(HaleyHeard.normalize('setting an alarm is easy'), 'setting an alarm is easy');
    expect(HaleyHeard.normalize('Tell me a joke'), 'Tell me a joke');
  });
}
