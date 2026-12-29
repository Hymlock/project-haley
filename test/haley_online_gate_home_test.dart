import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_online_gate.dart';
import 'package:private_agent/services/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> prefs(Map<String, Object> v) async {
    SharedPreferences.setMockInitialValues(v);
    await SettingsService.instance.refresh().timeout(const Duration(seconds: 5), onTimeout: () {});
  }

  test('with Online off, only the owner\'s own local Home Assistant host may connect', () async {
    await prefs({'smart_home_enabled': true, 'smart_home_ha_url': 'http://192.168.1.20:8123', 'haley_online_allowed': false});
    expect(HaleyOnlineGate.homeHub('192.168.1.20'), isTrue);
    expect(HaleyOnlineGate.homeHub('192.168.1.21'), isFalse);
    expect(HaleyOnlineGate.homeHub('example.com'), isFalse);
    await prefs({'smart_home_enabled': true, 'smart_home_ha_url': 'https://myhome.ui.nabu.casa', 'haley_online_allowed': false});
    expect(HaleyOnlineGate.homeHub('myhome.ui.nabu.casa'), isFalse);
    await prefs({'smart_home_enabled': false, 'smart_home_ha_url': 'http://192.168.1.20:8123'});
    expect(HaleyOnlineGate.homeHub('192.168.1.20'), isFalse);
  });
}
