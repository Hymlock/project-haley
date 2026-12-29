import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/system_diagnostics_service.dart';

void main() {
  test('Android wake ingress diagnostics contain only fixed phase labels', () {
    final source = File('android/app/src/main/java/com/local/haley/agent/'
        'HaleyAssistantSessionService.java').readAsStringSync();
    final route = source.split('private void routeOne(final String said) {').last;
    final ingress = route.split('if (heard != null) heard.setText(said);').first;
    final logging = RegExp(r'panelLog\(([^;]+)\);')
        .allMatches(ingress).map((call) => call[1]).toList();
    expect(logging, ['"request normalized"', '"request received"']);
  });
  test('missing and invalid facts do not become believable numbers', () {
    final words = SystemDiagnosticsService.describe({
      'availRamMb': 0,
      'totalRomGb': 64,
      'freeRomGb': 65,
      'batteryLevel': 101,
      'isCharging': 'false',
      'batteryTempC': double.nan,
    });
    expect(words, contains('could not read memory'));
    expect(words, contains('could not read internal storage'));
    expect(words, contains('could not read the battery level'));
    expect(words, contains('could not tell whether'));
    expect(words, contains('could not read battery temperature'));
    expect(words, isNot(contains('101')));
  });

  test('real zeros and negatives are not treated as unavailable', () {
    final words = SystemDiagnosticsService.describe({
      'totalRamMb': 4096,
      'availRamMb': 0,
      'totalRomGb': 64,
      'freeRomGb': 0,
      'batteryLevel': 0,
      'isCharging': false,
      'batteryTempC': -1.5,
    });
    expect(words, contains('0.0 GiB free of 4.0 GiB'));
    expect(words, contains('0 GiB available of 64 GiB'));
    expect(words, contains('Battery is at 0 percent'));
    expect(words, contains('not charging'));
    expect(words, contains('Battery temperature is -1.5'));
    expect(words, isNot(contains('core temperature')));
  });
}
