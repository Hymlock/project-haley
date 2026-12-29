import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_register_speech_variety_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('screen speech varies a cached line, not the meaning', () async {
    await verifyRegisterSpeechVariety(wake: false);
  });
  test('wake panel varies a cached line, not the meaning', () async {
    await verifyRegisterSpeechVariety(wake: true);
  });
}
