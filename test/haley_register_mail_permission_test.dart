
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_app_control.dart';
import 'package:private_agent/services/haley_mail.dart';
import 'package:private_agent/services/haley_email_route.dart';
import 'package:private_agent/services/haley_permission_offer.dart';
import 'package:private_agent/services/haley_questions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/haley_both_ways.dart';

class _SettingsHost implements HaleyAppHost {
  final opened = <AppPage>[];
  @override
  Future<bool> openPage(AppPage page) async { opened.add(page); return true; }
}

class _MailBoundary extends HaleyMail {
  int reads = 0, sends = 0;
  @override
  Future<MailFetch> fetch({List<ConnectedAccount>? accounts, int limit = 5,
      String? search, String? from, int chars = 600}) async {
    reads++;
    return (items: <MailItem>[], error: 'Synthetic mail result');
  }
  @override
  Future<String?> send(ConnectedAccount a, {required String to,
      required String subject, required String body}) async {
    sends++;
    return 'Synthetic refusal';
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('named sender is recognized in the envelope, not copied text', () {

    final sender = RegExp(r' (?:from|using|with|through) my (gmail|outlook)\b', caseSensitive: false);
    const named = 'send an email from my Gmail to person@example.com saying Hello from my Outlook';
    final parsed = HaleyEmailRoute.readNamed(named, sender);
    expect(parsed?.$1, 'gmail');
    expect(parsed?.$2.address, 'person@example.com');
    expect(parsed?.$2.body, 'Hello from my Outlook');
    const words = 'draft an email to person@example.com with subject Notes from my Gmail saying Hello from my Outlook';
    expect(HaleyEmailRoute.readNamed(words, sender), isNull);
    expect(HaleyEmailRoute.read(words)?.body, 'Hello from my Outlook');
  });

  for (final wake in [false, true]) {
    for (final online in [false, true]) {
      for (final words in ['check my gmail', 'send an email from my gmail to person@example.com saying synthetic hello']) {
        test('${wake ? 'wake' : 'app'}: $words, online=$online', () async {
          final h = await HaleyBothWays.start(binding, standIn: false);
          final host = _SettingsHost();
          final previousHost = HaleyAppControl.instance.host;
          final previousRoute = HaleyAccountRoute.instance;
          final mail = _MailBoundary();
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(HaleyAccounts.onlineKey, online);
          await prefs.setBool(HaleyAccounts.keyOn, !online);
          HaleyAccountRoute.instance = HaleyAccountRoute(mail: mail);
          HaleyAppControl.instance.host = host;
          HaleyPermissionOffer.instance.offer('');
          HaleyQuestions.instance.clear();
          addTearDown(() {
            HaleyPermissionOffer.instance.offer('');
            HaleyQuestions.instance.clear();
            HaleyAccountRoute.instance = previousRoute;
            HaleyAppControl.instance.host = previousHost;
          });
          if (wake) { await h.card(words); } else { await h.screen(words); }
          final heard = h.spoken.isEmpty ? h.spokenLocally : h.spoken;
          expect((mail.reads, mail.sends), (0, 0));
          expect(h.result['launch'], isNull);
          expect(h.trace.any((x) => x.contains('url_launcher') || x.contains('android_intent.launch')), isFalse);
          expect(heard, allOf(contains(online ? 'Online accounts' : 'Online features'),
            contains(HaleyPermissionOffer.question)));
          if (!wake) expect(h.spoken, isEmpty, reason: 'named mailbox handling stays private');
          expect(host.opened, isEmpty);
          if (wake) {
            await h.card('yes');
            expect(h.result['launch'], 'haley-permissions');
            expect(host.opened, isEmpty);
          } else {
            await h.screen('yes');
            expect(host.opened, [AppPage.permissions]);
          }
          expect((mail.reads, mail.sends), (0, 0));
          expect(prefs.getBool(HaleyAccounts.onlineKey), online);
          expect(prefs.getBool(HaleyAccounts.keyOn), !online);
        });
      }
    }
  }
}
