import 'package:flutter_test/flutter_test.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('the flash lite spelling uses exactly one torch call on each surface', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final calls = <Object?>[];
    h.answers['com.privateagent/accessibility.setTorch'] = (args) {
      calls.add(args);
      return true;
    };
    const words = 'turn on the flash lite';
    await h.screen(words);
    expect(calls, [{'enable': true}]);
    expect(h.spoken, 'Flashlight on.');
    calls.clear();
    await h.card(words);
    expect(calls, [{'enable': true}]);
    expect(h.spoken, 'Flashlight on.');
    await h.card('What is a flash lite?');
    expect(calls, hasLength(1), reason: 'a question must not operate a device switch');
  });
}
