import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

/// The owner's own words from the phone's log, Dec 13.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a volume by a few counts the phone\'s steps, with or without a stray "and"', () {
    for (final t in ['And volume down by three', 'Turn volume down by three', 'volume down by 3']) {
      expect(HaleyStandardCommands.volumeAsk(t), (op: 'lower', stream: '', percent: 20), reason: t);
    }
    expect(HaleyStandardCommands.volumeAsk('Turn volume up by three'), (op: 'raise', stream: '', percent: 20));
    expect(HaleyStandardCommands.volumeAsk('turn it down by 10 percent')?.percent, 10);
    expect(HaleyStandardCommands.volumeAsk('turn it down by 3 percent')?.percent, 3);
    expect(HaleyStandardCommands.volumeAsk('turn it up by 30')?.percent, 30);
  });

  test('her sensor suite opens by that name', () {
    for (final t in ['Pull up your sensor suite', 'Go to your sensor suite', 'show me the sensor suite', 'take me to the sensor suite', 'open your sensors']) {
      final m = HaleyAppControl.match(t);
      expect(m is OpenPage ? m.page : m, AppPage.sensors, reason: t);
    }
  });
}
