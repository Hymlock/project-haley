import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_own_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('the offline engine is read back like any setting, in the owner\'s words', () async {
    final voice = MethodChannel('com.local.haley/local_voice');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(voice, (c) async =>
        c.method == 'engine' ? {'cores': 0, 'usual': 4, 'most': 8, 'context': 4096, 'largest': 8192, 'temperature': 7, 'tunable': true} : null);
    for (final (said, want) in [
      ('what are my engine cores set to', '4 cores'),
      ('what is my offline context set to', '4096 tokens'),
      ('what is the answer temperature set to', '0.7'),
    ]) {
      final reply = (await HaleyOwnSettings.instance.answer(said))?.spoken;
      expect(reply, contains(want), reason: said);
    }
  });
}
