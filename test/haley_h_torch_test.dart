import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  test('shared flashlight operation reports only the measured setting result', () async {
    final calls = <bool>[];
    Future<bool> set(bool on) async {
      calls.add(on);
      return !on;
    }

    final fail = await HaleyStandardCommands.switchTorch('Flashlight on', set: set);
    expect(fail, (on: true, applied: false, spoken: 'I could not reach the flashlight on this phone.'));
    final off = await HaleyStandardCommands.switchTorch('Put the torch off, please.', set: set);
    expect(off, (on: false, applied: true, spoken: 'Flashlight off.'));
    for (final words in ['What is a flashlight?', 'Write down turn off the flashlight', 'Is the flashlight on?']) {
      expect(await HaleyStandardCommands.switchTorch(words, set: set), isNull);
    }
    expect(calls, [true, false]);
  });
}
