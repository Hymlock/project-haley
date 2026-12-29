import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_internet_offer.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cases = {
    'What is the weather in Portland tomorrow?': JarvisIntentType.weather,
    'Give me the latest news': JarvisIntentType.news,
    'Search the web for pleated paper': JarvisIntentType.webSearch,
  };

  for (final entry in cases.entries) {
    test('Home refuses ${entry.value.name} when Online is off', () async {
      SharedPreferences.setMockInitialValues({'haley_online_allowed': false});
      expect(JarvisIntent.fallback(entry.key).type, entry.value);
      var clients = 0;
      final turn = HaleyHeadlessTurn(
        quick: const [],
        documentReply: (_) async => null,
        documentGoal: (_) async => null,
        jobs: () async => null,
      );
      final result = await HttpOverrides.runZoned(
        () => turn.run(entry.key),
        createHttpClient: (_) {
          clients++;
          throw StateError('Online is off; no HTTP client may be opened.');
        },
      );
      expect(result['handled'], isTrue);
      expect(result['spoken'], contains('online features are off'));
      expect(clients, 0);
      expect(result['spoken'], isNot(contains('Want me to')), reason: 'nothing is offered while the phone is locked');
    });
  }

  test('unlocked, the card offers to go online itself; anything but a yes drops it', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': false});
    await SettingsService.instance.refresh();
    final was = HaleyHeadlessTurn.cardUnlocked;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() => HaleyHeadlessTurn.cardUnlocked = was);
    final turn = HaleyHeadlessTurn(quick: const [], documentReply: (_) async => null, documentGoal: (_) async => null, jobs: () async => null);
    expect((await turn.run('how is my commute'))['spoken'], endsWith('Want me to turn them on?'));
    expect(HaleyInternetOffer.instance.pending, 'how is my commute');
    expect((await turn.run('no'))['spoken'], 'Okay, I will stay offline.');
    expect(SettingsService.instance.onlineAllowed, isFalse);
    expect((await turn.run('planes above me'))['spoken'], endsWith('Want me to turn them on?'));
    await turn.run('what time is it');
    expect(HaleyInternetOffer.instance.pending, isNull);
  });
}
