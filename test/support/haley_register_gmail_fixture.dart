import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_first_slice.dart';
import 'package:private_agent/services/haley_mail.dart';

import 'haley_both_ways.dart';

const sampleGmailRequest = 'check my gmail';
const _gmailSubject = 'Synthetic Gmail subject';
const _otherSubject = 'Unrelated mailbox subject';

class _SyntheticAccounts extends HaleyAccounts {
  _SyntheticAccounts({required bool gmailConnected})
    : records = [
        if (gmailConnected)
          ConnectedAccount(
            service: AccountService.google,
            email: 'qa-google@example.test',
            at: DateTime(2026),
          ),
        ConnectedAccount(
          service: AccountService.microsoft,
          email: 'qa-work@example.test',
          at: DateTime(2026),
        ),
      ];

  final List<ConnectedAccount> records;

  @override
  Future<List<ConnectedAccount>> list() async => records;

  @override
  Future<String?> blocked() async => null;
}

class _SyntheticMail extends HaleyMail {
  _SyntheticMail(this.source) : super(accounts: source);

  final _SyntheticAccounts source;
  final scopes = <List<AccountService>>[];

  @override
  Future<MailFetch> fetch({
    List<ConnectedAccount>? accounts,
    int limit = 5,
    String? search,
    String? from,
    int chars = 600,
  }) async {
    final requested = accounts ?? source.records;
    scopes.add([for (final item in requested) item.service]);
    return (
      error: null,
      items: [
        for (final item in requested)
          (
            account: item.email,
            from: 'Demo',
            subject: item.service == AccountService.google
                ? _gmailSubject
                : _otherSubject,
            snippet: 'Synthetic body.',
            at: null,
            seen: false,
            address: 'sender@example.test',
          ),
      ],
    );
  }
}

final class RegisterGmailFixture {
  RegisterGmailFixture({bool gmailConnected = true}) {
    final accounts = _SyntheticAccounts(gmailConnected: gmailConnected);
    mail = _SyntheticMail(accounts);
    route = HaleyAccountRoute(accounts: accounts, mail: mail);
  }

  late final _SyntheticMail mail;
  late final HaleyAccountRoute route;
  void Function() _restore = () {};

  void seed(HaleyBothWays h) {
    final old = HaleyAccountRoute.instance;
    final standIn = answererForTest;
    _restore = () {
      route.clearContext();
      HaleyAccountRoute.instance = old;
      answererForTest = standIn;
      h.installHandlers();
    };
    mail.scopes.clear();
    HaleyAccountRoute.instance = route;
    answererForTest = null;
    h.installHandlers();
  }

  String verify(HaleyBothWays h, {required bool wake, bool missing = false}) {
    try {
      final reply = wake ? h.spoken : h.spokenLocally;
      if (missing) {
        expect(mail.scopes, isEmpty);
        expect(reply, contains('No Gmail account is connected'));
      } else {
        expect(mail.scopes, [
          [AccountService.google],
        ]);
        expect(reply, contains(_gmailSubject));
        expect(reply, isNot(contains(_otherSubject)));
      }
      if (wake) {
        expect(h.result['privateRead'], true);
      } else {
        expect(h.spoken, isEmpty, reason: 'mail results stay out of the transcript');
      }
      return 'gmail-inbox-private';
    } finally {
      _restore();
    }
  }
}
