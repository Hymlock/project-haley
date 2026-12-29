// "Is my Bluetooth on": a phone switch is read through the shell and said as the phone reports it.
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaleyStandardCommands make(String value, {bool shellOn = true}) => HaleyStandardCommands(
        launch: (s) async => true,
        shell: (c) async => !shellOn ? null : c.contains('HALEY_READY') ? 'HALEY_READY' : value,
      );

  test('a switch is read, not flipped', () async {
    expect((await make('1').answer('is my bluetooth on'))!.spoken, 'Bluetooth is on.');
    expect((await make('0').answer('Is the wifi on?'))!.spoken, 'Wi-Fi is off.');
    expect((await make('false').answer('do I have location turned on'))!.spoken, 'Location is off.');
    expect((await make('1').answer('is airplane mode on'))!.spoken, 'Airplane mode is on.');
    expect((await make('1', shellOn: false).answer('is my bluetooth on'))!.spoken, contains('Reconnect'));
  });

  test('the app reads the switch itself when the shell is refused the read', () async {
    HaleyStandardCommands.nativeSetting = (check) async => check.contains('bluetooth_on') ? '1' : null;
    addTearDown(() => HaleyStandardCommands.nativeSetting = (check) async => null);
    // No shell at all: still answered.
    expect((await make('', shellOn: false).answer('is my bluetooth on'))!.spoken, 'Bluetooth is on.');
    // The shell's read is an error text; the switch did not flip, so its panel is opened.
    final said = (await make('Exception occurred').answer('turn off bluetooth'))!.spoken;
    expect(said, startsWith('Android did not switch it, so it is still on.'));
  });

  test('dates come from the calendar', () async {
    final c = HaleyStandardCommands(launch: (s) async => true, clock: () => DateTime(2026, 12, 10, 20));
    Future<String> ask(String t) async => (await c.answer(t))!.spoken;
    expect(await ask('what day is Christmas this year'), 'Christmas is on Friday, December 25, 2026.');
    expect(await ask('when is thanksgiving'), 'Thanksgiving is on Thursday, November 25, 2027.');
    expect(await ask('what day was thanksgiving this year'), 'Thanksgiving was on Thursday, November 26, 2026.');
    expect(await ask('when is easter next year'), 'Easter is on Sunday, March 28, 2027.');
    expect(await ask("what day of the week is new year's day"), 'New years day is on Friday, January 1, 2027.');
    expect(await ask('what day is july 4 2027'), 'July 4 is on Sunday, July 4, 2027.');
    expect(c.wants('when is my dentist appointment'), isFalse);
  });

  test('other questions are left alone', () {
    expect(make('1').wants('is my order on the way'), isFalse);
    expect(make('1').wants('is the oven on'), isFalse);
  });

  test('how many of one unit in another', () async {
    expect((await make('1').answer('how many ounces in a pound'))!.spoken, '1 pound is 16 ounces.');
    expect((await make('1').answer('How many feet are there in a mile?'))!.spoken, '1 mile is 5280 feet.');
  });

  test('softeners and complaints are the plain request', () {
    final c = make('1');
    for (final t in ['turn the brightness down a bit', "it's too bright", 'its too loud', 'turn the volume up a little', 'make the screen brighter please', 'this is way too quiet']) {
      expect(c.wants(t), isTrue, reason: t);
    }
    expect(c.wants('it is too late'), isFalse);
  });
}
