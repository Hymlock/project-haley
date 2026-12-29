// "Opened" only when something came up (owner's phone, Dec 12).
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_arrival.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(HaleyArrival.channel, null));

  Future<(bool, int)> run(List<bool?> came, {bool start = true, bool channel = true}) async {
    var starts = 0, looks = 0;
    if (channel) {
      messenger.setMockMethodCallHandler(HaleyArrival.channel, (call) async {
        if (call.method == 'mark') return [true, 3, null];
        expect((call.arguments as Map)['mark'], [true, 3, null]);
        return came[looks++];
      });
    }
    final up = await HaleyArrival.open(() async { starts++; return start; });
    return (up, starts);
  }

  test('came up, came up the second time, never came up, cannot be told, refused', () async {
    expect(await run([true]), (true, 1));
    expect(await run([false, true]), (true, 2));
    expect(await run([false, false]), (false, 2));
    expect(await run([null]), (true, 1));
    expect(await run([], start: false), (false, 1));
  });

  // Owner's phone, Dec 12: a closed Google Calendar never opened from Haley's own start.
  test('an app that did not come up is tried the other ways in, and the known way goes first', () async {
    Future<(bool, int, String)> app({required int known, required bool again, bool came = false}) async {
      var starts = 0;
      final asked = <String>[];
      messenger.setMockMethodCallHandler(HaleyArrival.channel, (call) async {
        if (call.method == 'again') asked.add('again ${(call.arguments as Map)['door']}');
        return switch (call.method) { 'mark' => [false, 3, 'home'], 'known' => known, 'again' => again, _ => came };
      });
      final up = await HaleyArrival.open(() async { starts++; return true; }, package: 'cal', app: true);
      return (up, starts, asked.join());
    }
    expect(await app(known: 0, again: true), (true, 1, 'again 1'));
    expect(await app(known: 0, again: false), (false, 1, 'again 1'));
    expect(await app(known: 0, again: true, came: true), (true, 1, ''));
    expect(await app(known: 2, again: true), (true, 0, 'again 2'));
    expect(await app(known: 2, again: false, came: true), (true, 1, 'again 2'));
  });

  test('without the phone side the start is the answer', () async => expect(await run([], channel: false), (true, 1)));
}
