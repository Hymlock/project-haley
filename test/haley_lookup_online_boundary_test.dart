import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_look_up.dart';
import 'package:private_agent/services/jarvis_tools_service.dart';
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
    test(
      'weather respects Online before location and after location: $initiallyOnline',
      () async {
        await settings.setOnlineAllowed(initiallyOnline);
        final previous = JarvisToolsService.weatherFix;
        var locationReads = 0, requests = 0;
        JarvisToolsService.weatherFix = () async {
          locationReads++;
          await settings.setOnlineAllowed(false);
          return (lat: 1.25, lon: 2.5);
        };
        addTearDown(() => JarvisToolsService.weatherFix = previous);
        final tools = JarvisToolsService.forWebTest(
          MockClient((_) async {
            requests++;
            return http.Response('Synthetic weather data', 200);
          }),
          () => settings.onlineAllowed,
        );
        expect(await tools.getWeather(''), contains('Online features are off'));
        expect(locationReads, initiallyOnline ? 1 : 0);
        expect(requests, 0);
      },
    );
  }

  test(
    'revoking Online after the first news provider prevents another dispatch',
    () async {
      final hosts = <String>[];
      final tools = JarvisToolsService.forWebTest(
        MockClient((request) async {
          hosts.add(request.url.host);
          await settings.setOnlineAllowed(false);
          await settings.setOnlineAllowed(true);
          return http.Response('', 503);
        }),
        () => settings.onlineAllowed,
      );
      expect(
        await tools.getLiveNews('synthetic headlines'),
        contains('Online features are off'),
      );
      expect(hosts, ['news.google.com']);
    },
  );

  test(
    'revoking Online cancels a completed search before any synthesis',
    () async {
      var replies = 0;
      const question = 'look up a synthetic public topic';
      final result = await HaleyLookUp.answer(
        const JarvisIntent(
          type: JarvisIntentType.webSearch,
          spoken: '',
          toolArg: 'synthetic public topic',
        ),
        question,
        search: (_) async {
          await settings.setOnlineAllowed(false);
          await settings.setOnlineAllowed(true);
          return 'Synthetic search evidence';
        },
        respond: (_) async {
          replies++;
          return 'Stale synthetic response';
        },
      );
      expect(result, contains('Online permissions changed'));
      expect(replies, 0);
    },
  );
}
