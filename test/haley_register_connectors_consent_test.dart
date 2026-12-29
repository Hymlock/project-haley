
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_connectors.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

class _SettingsHost implements HaleyAppHost {
  final opened = <AppPage>[];
  @override
  Future<bool> openPage(AppPage page) async { opened.add(page); return true; }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final wake in [false, true]) {
    for (final online in [false, true]) {
      test('${wake ? 'wake' : 'app'} connector refusal opens only Settings: online=$online', () async {
        final h = await HaleyBothWays.start(binding, standIn: false);
        final host = _SettingsHost();
        final app = HaleyAppControl.instance.host;
        final route = HaleyAccountRoute.instance;
        final oldSheet = HaleyAccountRoute.showConnect;
        var sheet = 0, lookup = 0, signIn = 0;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(HaleyAccounts.onlineKey, online);
        await prefs.setBool(HaleyAccounts.keyOn, !online);
        HaleyAccountRoute.instance = HaleyAccountRoute(connectors: HaleyConnectors(
          lookup: (String name) async { lookup++; return <InternetAddress>[]; },
          open: (Uri address) async { signIn++; return false; },
        ));
        HaleyAccountRoute.showConnect = (_) async { sheet++; };
        HaleyAppControl.instance.host = host;
        HaleyQuestions.instance.clear();
        HaleyPermissionOffer.instance.offer('');
        addTearDown(() {
          HaleyAccountRoute.instance = route;
          HaleyAccountRoute.showConnect = oldSheet;
          HaleyAppControl.instance.host = app;
          HaleyQuestions.instance.clear();
          HaleyPermissionOffer.instance.offer('');
        });
        const words = 'connect Haley to Todoist';
        if (wake) { await h.card(words); } else { await h.screen(words); }
        expect((sheet, lookup, signIn), (0, 0, 0), reason: 'no picker, DNS or sign-in while either switch is off');
        final heard = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
        expect(heard, contains(online ? 'Online accounts' : 'Online features'));
        expect(heard, contains(HaleyPermissionOffer.question));
        expect(host.opened, isEmpty);
        if (wake) {
          await h.card('yes');
          expect(h.result['launch'], 'haley-permissions');
          expect(host.opened, isEmpty);
        } else {
          await h.screen('yes');
          expect(host.opened, [AppPage.permissions]);
        }
        expect((sheet, lookup, signIn), (0, 0, 0));
        expect(prefs.getBool(HaleyAccounts.onlineKey), online);
        expect(prefs.getBool(HaleyAccounts.keyOn), !online);
      });
    }
  }

  test('with both switches on the app opens only the named connector picker', () async {
    final h = await HaleyBothWays.start(binding, standIn: false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(HaleyAccounts.onlineKey, true);
    await prefs.setBool(HaleyAccounts.keyOn, true);
    final oldSheet = HaleyAccountRoute.showConnect;
    final selections = <String>[];
    HaleyAccountRoute.showConnect = (name) async { selections.add(name); };
    addTearDown(() => HaleyAccountRoute.showConnect = oldSheet);

    await h.screen('connect Haley to Todoist');
    expect(selections.map((name) => name.toLowerCase()), ['todoist']);
    expect(h.spokenLocally, isNot(contains('connected already')));
    expect(h.result['launch'], isNull);
  });
}
