import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('automatic greeting is not replayed after a restart on the same day', () async {
    SharedPreferences.setMockInitialValues({
      'haley_auto_greeting_local_day': 20261210,
    });
    final settings = SettingsService.instance;
    await settings.init();
    expect(await settings.claimAutomaticGreeting(DateTime(2026, 12, 10, 7)), false);
    expect(await settings.claimAutomaticGreeting(DateTime(2026, 12, 11, 7)), true);
    expect(await settings.claimAutomaticGreeting(DateTime(2026, 12, 11, 8)), false);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('haley_auto_greeting_local_day'), 20261211);
  });
}
