import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_google_media.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

class _FakeDrive extends HaleyGoogleMedia {
  var calls = 0;
  @override
  Future<({List<DriveHit> hits, String? error})> search(
    String words, {
    int limit = 5,
  }) async {
    calls++;
    return (
      hits: const [
        (
          id: 'one',
          name: 'Synthetic report alpha',
          type: 'text/plain',
          modified: null,
        ),
        (
          id: 'two',
          name: 'Synthetic report beta',
          type: 'text/plain',
          modified: null,
        ),
      ],
      error: null,
    );
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    test(
      'ordinary Drive result follow-up stays private with Online selected (wake=$wake)',
      () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        SharedPreferences.setMockInitialValues({
          HaleyAccounts.onlineKey: true,
          HaleyAccounts.keyOn: true,
          'ai_provider': 'ollama',
          'ai_base_url': 'https://haley-drive-fixture.invalid/v1',
        });
        final settings = SettingsService.instance;
        await settings.init();
        await settings.refresh();
        final ai = AiService.instance;
        final before = (
          ai.onlineForTest,
          ai.routeModelForTest,
          ai.chatModelForTest,
        );
        final providerPrompts = <Object>[];
        ai.onlineForTest = (messages) async {
          providerPrompts.add(messages);
          return 'I have no prior result.';
        };
        ai.routeModelForTest = () async => 'online';
        ai.chatModelForTest = () async => 'online';
        final previous = HaleyAccountRoute.instance;
        final fake = _FakeDrive();
        var now = DateTime.now();
        HaleyAccountRoute.instance = HaleyAccountRoute(
          google: fake,
          now: () => now,
        );
        addTearDown(() async {
          HaleyAccountRoute.instance.clearContext();
          HaleyAccountRoute.instance = previous;
          ai.onlineForTest = before.$1;
          ai.routeModelForTest = before.$2;
          ai.chatModelForTest = before.$3;
          await settings.setOnlineAllowed(false);
        });
        Future<void> ask(String words, {bool fresh = true}) async {
          if (wake) {
            await h.card(words, fresh: fresh);
          } else {
            await h.screen(words, fresh: fresh);
          }
        }

        String heard() => h.spoken.isEmpty ? h.spokenLocally : h.spoken;
        await ask('search my drive for synthetic reports');
        expect(heard(), contains('Synthetic report beta'));
        expect(fake.calls, 1);
        expect(providerPrompts, isEmpty);

        await ask('What was the second result?', fresh: false);
        expect(heard(), contains('Synthetic report beta'));
        expect(heard(), isNot(contains('Synthetic report alpha')));
        expect(fake.calls, 1);
        expect(providerPrompts, isEmpty);
        expect(h.result['launch'], isNull);
        if (wake) {
          expect(h.result['privateRead'], true);
        } else {
          expect(h.spoken, isEmpty);
        }

        now = now.add(const Duration(minutes: 3));
        await ask('What was the second result?', fresh: false);
        expect(heard(), contains('Search Drive again'));
        expect(heard(), isNot(contains('Synthetic report beta')));
        expect(fake.calls, 1);
        expect(providerPrompts, isEmpty);
        await ask('search my drive for synthetic reports', fresh: false);
        expect(fake.calls, 2);

        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(HaleyAccounts.keyOn, false);
        await ask('What was the second result?', fresh: false);
        expect(heard(), contains('Search Drive again'));
        expect(heard(), isNot(contains('Synthetic report beta')));
        expect(fake.calls, 2);
        expect(providerPrompts, isEmpty);
      },
    );
  }
}
