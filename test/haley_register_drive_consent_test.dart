
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_google_media.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

class _SettingsHost implements HaleyAppHost {
  final opened = <AppPage>[];
  @override
  Future<bool> openPage(AppPage page) async { opened.add(page); return true; }
}

class _DriveBoundary extends HaleyGoogleMedia {
  final requested = <String>[];
  bool hasBudget = false;
  @override
  Future<({List<DriveHit> hits, String? error})> search(String words, {int limit = 5}) async {
    requested.add(words);
    if (hasBudget) {
      return (hits: [(id: 'fixture-id', name: 'Budget fixture', type: 'text/plain', modified: null)], error: null);
    }
    return (hits: <DriveHit>[], error: 'Synthetic Drive result. No service was contacted.');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final online in [false, true]) {
      test('${wake ? 'wake' : 'app'} Drive switch refusal stays private and avoids the provider: online=$online', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final host = _SettingsHost();
        final originalHost = HaleyAppControl.instance.host;
        final originalRoute = HaleyAccountRoute.instance;
        final provider = _DriveBoundary();
        final foundLocal = <String>[];
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(HaleyAccounts.onlineKey, online);
        await prefs.setBool(HaleyAccounts.keyOn, !online);
        HaleyAccountRoute.instance = HaleyAccountRoute(google: provider, findFile: (name) async {
          foundLocal.add(name);
          return null;
        });
        HaleyAppControl.instance.host = host;
        HaleyQuestions.instance.clear();
        HaleyPermissionOffer.instance.offer('');
        addTearDown(() {
          HaleyAccountRoute.instance = originalRoute;
          HaleyAppControl.instance.host = originalHost;
          HaleyQuestions.instance.clear();
          HaleyPermissionOffer.instance.offer('');
        });
        for (final words in [
          'find the budget in my drive',
          'read the budget from my drive',
          'download budget from my drive',
          'upload notes.docx to my drive',
        ]) {
          if (wake) { await h.card(words); } else { await h.screen(words); }
          expect(provider.requested, isEmpty, reason: words);
          expect(foundLocal, isEmpty, reason: words);
          final heard = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
          expect(heard, allOf(contains(online ? 'Online accounts' : 'Online features'),
            contains(HaleyPermissionOffer.question)), reason: words);
          if (!wake) expect(h.spoken, isEmpty, reason: 'private Drive response, not transcript');
        }
        expect(host.opened, isEmpty);
        if (wake) {
          await h.card('yes');
          expect(h.result['launch'], 'haley-permissions');
          expect(host.opened, isEmpty);
        } else {
          await h.screen('yes');
          expect(host.opened, [AppPage.permissions]);
        }
        expect(provider.requested, isEmpty);
        expect(foundLocal, isEmpty);
        expect(prefs.getBool(HaleyAccounts.onlineKey), online);
        expect(prefs.getBool(HaleyAccounts.keyOn), !online);
      });
    }
  }

  for (final wake in [false, true]) {
    test('${wake ? 'wake' : 'app'} keeps an enabled Drive search private', () async {
      final h = await HaleyBothWays.start(binding, standIn: false);
      final provider = _DriveBoundary()..hasBudget = true;
      final original = HaleyAccountRoute.instance;
      HaleyAccountRoute.instance = HaleyAccountRoute(google: provider);
      addTearDown(() => HaleyAccountRoute.instance = original);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(HaleyAccounts.onlineKey, true);
      await prefs.setBool(HaleyAccounts.keyOn, true);

      const ask = 'find the budget in my drive';
      if (wake) { await h.card(ask); } else { await h.screen(ask); }
      expect(provider.requested, ['the budget']);
      expect(h.spoken.isEmpty ? h.spokenLocally : h.spoken, 'In your Drive: Budget fixture.');
      if (!wake) expect(h.spoken, isEmpty);
      expect(h.asked, isEmpty);
    });
  }
}
