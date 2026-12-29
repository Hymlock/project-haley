import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_standard_commands.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('call log questions open the call history and claim nothing', () async {
    IntentSpec? sent;
    final c = HaleyStandardCommands(launch: (s) async { sent = s; return true; });
    expect((await c.answer('who called me'))?.spoken, contains('opened your call history'));
    expect(sent?.data, 'content://call_log/calls');
    expect((await c.answer('did I miss any calls'))?.spoken, contains('call history'));
    expect((await c.answer('block this number'))?.spoken, contains('Block'));
  });
  test('nfc, data usage and redial open the right Android page; misheard flashlight is understood', () async {
    final sent = <String>[];
    final c = HaleyStandardCommands(launch: (s) async { sent.add(s.action); return true; });
    expect((await c.answer('turn on nfc'))?.spoken, contains('NFC'));
    expect((await c.answer('how much data have I used'))?.spoken, contains('data usage'));
    expect((await c.answer('redial the last number'))?.spoken, contains('Recents'));
    expect(sent, ['android.settings.NFC_SETTINGS', 'android.settings.DATA_USAGE_SETTINGS', 'android.intent.action.DIAL']);
    expect(c.wants('turned off the flashlight'), c.wants('turn off the flashlight'));
  });
  test('open YouTube or Chrome and search opens that search; offline it offers first', () async {
    final sent = <IntentSpec>[];
    final c = HaleyStandardCommands(online: () => true, launch: (s) async { sent.add(s); return true; });
    expect((await c.answer('open youtube and search for lofi music'))?.spoken, 'Searching YouTube for lofi music.');
    expect(sent.last.data, contains('search_query=lofi+music'));
    expect((await c.answer('open chrome and search for cats'))?.spoken, 'Searching your browser for cats.');
    expect(sent.last.extras['query'], 'cats');
    final off = HaleyStandardCommands(online: () => false, launch: (s) async { sent.add(s); return true; });
    sent.clear();
    expect(off.wants('open chrome and search for cats'), isTrue);
    await off.answer('open chrome and search for cats');
    expect(sent, isEmpty);
  });
  test('where am I says the real fix, or why there is none', () async {
    var fix = <String, Object?>{'status': 'ok', 'lat': 40.7128, 'lon': -74.006, 'accuracy': 12.0};
    final opened = <String?>[];
    var online = false;
    final c = HaleyStandardCommands(locate: () async => fix, online: () => online,
        launch: (s) async { opened.add(s.data); return true; });
    expect((await c.answer('where am I'))?.spoken, 'You are at 40.71280, -74.00600, to within about 12 meters.');
    expect(opened, isEmpty);
    online = true;
    expect((await c.answer("what's my location"))?.spoken, contains('opened it on your map'));
    fix = {'status': 'denied'};
    expect((await c.answer('where am I'))?.spoken, contains('Location permission is off'));
    fix = {'status': 'off'};
    expect((await c.answer('where am I'))?.spoken, contains('Location is off'));
  });
}
