
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/smart_home_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const request = 'turn off the living room lights';
  for (final wake in [false, true]) {
    for (final (name, enabled, local, grant) in [
      ('disabled Smart Home', false, true, false),
      ('remote hub with Online off', true, false, false),
      ('local permission denied', true, true, false),
      ('selected local hub with permission', true, true, true),
    ]) {
      test('${wake ? 'wake' : 'app'}: $name', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final home = SmartHomeService.instance;
        final settings = SettingsService.instance;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('smart_home_enabled', enabled);
        const localUrl = 'http://192.168.34.10:8123';
        await prefs.setString('smart_home_ha_url', local ? localUrl : 'https://example.com');
        await prefs.setBool('haley_online_allowed', false);
        await settings.init();
        await settings.reread();
        final methodCalls = <String>[];
        h.answers['haley/local_network.granted'] = (_) { methodCalls.add('granted'); return grant; };
        h.answers['haley/local_network.request'] = (_) { methodCalls.add('request'); return false; };
        final seen = <http.Request>[];
        final previous = home.clientForTest;
        final oldSocket = home.socketForTest;
        home.socketForTest = (_) async => throw StateError('No socket during fixture');
        home.clientForTest = MockClient((req) async {
          seen.add(req);
          if (req.url.path == '/api/states') {
            return http.Response(jsonEncode([fixture, {...fixture, 'entity_id': 'light.other',
              'attributes': {'friendly_name': 'Porch'}}]), 200);
          }
          if (req.method == 'GET') return http.Response(jsonEncode(fixture), 200);
          return http.Response('[]', 200);
        });
        addTearDown(() async {
          await home.stopLive();
          home.clientForTest = previous;
          home.socketForTest = oldSocket;
        });
        await home.checkLocalNetwork();
        methodCalls.clear();
        if (wake) { await h.card(request); } else { await h.screen(request); }
        final said = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
        expect(methodCalls, isNot(contains('request')), reason: 'an ordinary request must not launch a permission dialog');
        if (!grant) {
          expect(seen, isEmpty);
          expect(said, contains(!enabled ? 'Smart home is off' : local ? 'home network' : 'online features are off'));
        } else {
          final posts = seen.where((r) => r.method == 'POST').toList();
          expect(posts.single.url.host, '192.168.34.10');
          expect(posts.single.url.path, '/api/services/homeassistant/turn_off');
          expect(jsonDecode(posts.single.body)['entity_id'], 'light.living');
          expect(seen.every((r) => r.url.host == '192.168.34.10'), isTrue);
        }
        expect(prefs.getBool('haley_online_allowed'), isFalse);
      });
    }
  }
}

const fixture = {
  'entity_id': 'light.living',
  'state': 'on',
  'attributes': {'friendly_name': 'Living Room Lights'},
};
