import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_internet_offer.dart';

import 'support/haley_both_ways.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_place_hours.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test('place request stays offline until approved (wake=$wake)', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final settings = SettingsService.instance;
      await settings.setOnlineAllowed(false);
      var classifications = 0, locationReads = 0;
      h.answers['com.local.haley/embedded_chat.chat'] = (args) {
        if (!'$args'.contains('real-world place or business')) return 'NO';
        classifications++;
        return 'PLACE | synthetic store | none | hours';
      };
      h.answers['com.local.haley/location.fix'] = (_) {
        locationReads++;
        return {'status': 'ok', 'lat': 1.25, 'lon': 2.5};
      };
      const words = 'is the nearest synthetic store open';
      if (wake) {
        await h.card(words);
      } else {
        await h.screen(words);
      }
      expect(
        h.spoken,
        allOf(
          contains('online features are off'),
          contains('Want me to turn them on?'),
        ),
      );
      expect(classifications, 1);
      expect(locationReads, 0);
      expect(settings.onlineAllowed, isFalse);
      expect(HaleyInternetOffer.instance.pending, words);
      if (wake) {
        await h.card('no', fresh: false);
      } else {
        await h.screen('no', fresh: false);
      }
      expect(locationReads, 0);
      expect(settings.onlineAllowed, isFalse);
      expect(HaleyInternetOffer.instance.pending, isNull);
    });
  }

  for (final onlineAtStart in [false, true]) {
    test(
      'place lookup respects Online at start and after location: $onlineAtStart',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = SettingsService.instance;
        await prefs.reloadFlags();
        await prefs.setOnlineAllowed(onlineAtStart);
        addTearDown(() async {
          await prefs.setOnlineAllowed(false);
        });
        var locations = 0, requests = 0;
        final places = HaleyPlaceHours(
          client: MockClient((_) async {
            requests++;
            return http.Response('[]', 502);
          }),
        );
        final result = await places.answer(
          'synthetic store hours near me',
          locate: () async {
            locations++;
            await prefs.setOnlineAllowed(false);
            return (lat: 1.25, lon: 2.5);
          },
        );
        expect(
          requests,
          0,
          reason: 'do not transmit a fix after Online was switched off',
        );
        expect(locations, onlineAtStart ? 1 : 0);
        expect(result, contains('Online features are off'));
        expect(places.followUp('what are its hours'), isNull);
      },
    );
  }

  test(
    'turning Online back on cannot revive a previously revoked lookup',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = SettingsService.instance;
      await prefs.reloadFlags();
      await prefs.setOnlineAllowed(true);
      addTearDown(() async {
        await prefs.setOnlineAllowed(false);
      });
      var requests = 0;
      final places = HaleyPlaceHours(
        client: MockClient((_) async {
          requests++;
          return http.Response('[]', 502);
        }),
      );
      final result = await places.answer(
        'synthetic store hours near me',
        locate: () async {
          await prefs.setOnlineAllowed(false);
          await prefs.setOnlineAllowed(true);
          return (lat: 1.25, lon: 2.5);
        },
      );
      expect(requests, 0);
      expect(result, contains('Online permissions changed'));
    },
  );

  test(
    'revoking Online after a failed map response prevents a fallback provider',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = SettingsService.instance;
      await prefs.reloadFlags();
      await prefs.setOnlineAllowed(true);
      addTearDown(() async {
        await prefs.setOnlineAllowed(false);
      });
      var requests = 0;
      final places = HaleyPlaceHours(
        client: MockClient((_) async {
          requests++;
          await prefs.setOnlineAllowed(false);
          return http.Response('[]', 502);
        }),
      );
      final result = await places.answer(
        'synthetic store in a synthetic town hours',
      );
      expect(requests, 1);
      expect(result, contains('Online features are off'));
    },
  );
}
