import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/airspace_radar_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = SettingsService.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.reloadFlags();
    await settings.setOnlineAllowed(true);
  });
  tearDown(() async => settings.setOnlineAllowed(false));

  for (final initiallyOnline in [false, true]) {
    test('radar permission checked before location and after its result: $initiallyOnline', () async {
      await settings.setOnlineAllowed(initiallyOnline);
      var locationReads = 0, requests = 0;
      final radar = AirspaceRadarService(client: MockClient((_) async {
        requests++;
        return http.Response('', 502);
      }), here: () async {
        locationReads++;
        await settings.setOnlineAllowed(false);
        return (lat: 1.25, lon: 2.5);
      });
      expect(await radar.getSpokenAirspaceReport(), contains('Online features are off'));
      expect(locationReads, initiallyOnline ? 1 : 0);
      expect(requests, 0);
      expect(radar.isScanning, false);
      expect(radar.nearbyFlights, isEmpty);
    });
  }

  test('a revoked flight response cannot show aircraft or trigger the next provider', () async {
    var requests = 0;
    final radar = AirspaceRadarService(client: MockClient((_) async {
      requests++;
      await settings.setOnlineAllowed(false);
      return http.Response('{"states":[["a","TEST12","Test",0,0,2.55,1.25,9000,false,220,90,0]]}', 200);
    }), here: () async => (lat: 1.25, lon: 2.5));
    expect(await radar.getSpokenAirspaceReport(), contains('Online features are off'));
    expect(requests, 1);
    expect(radar.nearbyFlights, isEmpty);
    expect(radar.issPass, isNull);
  });

  test('foreground dialog and spoken report share the one scan', () async {
    var locations = 0, requests = 0;
    final fix = Completer<({double lat, double lon})?>();
    final radar = AirspaceRadarService(client: MockClient((r) async {
      requests++;
      if (r.url.host != 'opensky-network.org') return http.Response('', 503);
      return http.Response('{"states":[["a","TEST12","Test",0,0,2.55,1.25,9000,false,220,90,0]]}', 200);
    }), here: () { locations++; return fix.future; });
    final dialog = radar.scanAirspace();
    final reply = radar.getSpokenAirspaceReport();
    fix.complete((lat: 1.25, lon: 2.5));
    expect(await reply, contains('TEST12'));
    expect((await dialog).single.callsign, 'TEST12');
    expect((locations, requests), (1, 2));
  });
}