import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_internet_offer.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = SettingsService.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.reloadFlags();
    await settings.setOnlineAllowed(false);
    HaleyQuestions.instance.clear();
  });
  tearDown(() async {
    HaleyQuestions.instance.clear();
    await settings.setOnlineAllowed(false);
  });

  test(
    'a closed request neither opens settings nor repeats the original task',
    () async {
      var active = true, launches = 0;
      final offer = HaleyInternetOffer(
        setOnline: settings.setOnlineAllowed,
        onlineAllowed: () => settings.onlineAllowed,
        reachable: () async {
          active = false;
          return false;
        },
        launch: (_) async {
          launches++;
          return true;
        },
        waitForPanel: Duration.zero,
      );
      offer.offer('what time is it');
      final reply = await offer.answer('yes', active: () => active);
      expect(launches, 0);
      expect(reply?.retry, isNull);
      expect(reply?.spoken, contains('request ended'));
      expect(
        settings.onlineAllowed,
        true,
        reason: 'the already approved switch is not undone',
      );
    },
  );

  test(
    'an older offer does not override the newer choice to remain offline',
    () async {
      var checks = 0;
      final offer = HaleyInternetOffer(
        setOnline: settings.setOnlineAllowed,
        onlineAllowed: () => settings.onlineAllowed,
        reachable: () async {
          checks++;
          return true;
        },
      );
      offer.offer('what time is it');
      await settings.setOnlineAllowed(false);
      final reply = await offer.answer('yes');
      expect(reply?.retry, isNull);
      expect(reply?.spoken, contains('Online permissions changed'));
      expect(settings.onlineAllowed, isFalse);
      expect(checks, 0);
    },
  );

  for (final reachable in [false, true]) {
    test(
      'off then on invalidates an old waiting approval (reachable=$reachable)',
      () async {
        var launches = 0, checks = 0;
        final offer = HaleyInternetOffer(
          setOnline: settings.setOnlineAllowed,
          onlineAllowed: () => settings.onlineAllowed,
          reachable: () async {
            checks++;
            await settings.setOnlineAllowed(false);
            await settings.setOnlineAllowed(true);
            return reachable;
          },
          launch: (_) async {
            launches++;
            return true;
          },
          waitForPanel: Duration.zero,
        );
        offer.offer('what time is it');
        final result = await offer.answer('go online for that');
        expect(checks, 1);
        expect(launches, 0);
        expect(result?.retry, isNull);
        expect(result?.spoken, contains('Online permissions changed'));
        expect(offer.pending, isNull);
        expect(
          settings.onlineAllowed,
          isTrue,
          reason: 'the owner’s later switch choice is untouched',
        );
      },
    );
  }
}
