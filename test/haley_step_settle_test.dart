import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/screen_automation_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<int> waited(int? before, List<int?> marks) async {
    var i = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.privateagent/accessibility'),
        (call) async => call.method == 'screenMark' ? marks[i < marks.length ? i++ : marks.length - 1] : null);
    final clock = Stopwatch()..start();
    await ScreenAutomationService.instance.settle(before, const Duration(milliseconds: 1200));
    return clock.elapsedMilliseconds;
  }

  test('three screen transitions in a goal', () async {
    final total = await waited(1,[2,2]) + await waited(2,[3,4,4]) + await waited(4,[5,5]);
    print('Three stable transitions took $total ms');
    expect(total,lessThan(3000));
  });
  test('a step waits only until the screen changed and rests, never longer than the owner set', () async {
    expect(await waited(1, [2, 2]), lessThan(900));
    expect(await waited(1, [2, 3, 3]), lessThan(1050));
    // Nothing changed yet, or it cannot be read: the whole time, as before.
    expect(await waited(1, [1]), inInclusiveRange(1150, 1600));
    expect(await waited(1, [null]), inInclusiveRange(1150, 1600));
    expect(await waited(null, [2]), inInclusiveRange(1150, 1600));
  });
}
