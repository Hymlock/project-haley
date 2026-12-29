import 'dart:convert';
import 'dart:io';

import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_google_media.dart';
import 'package:private_agent/services/haley_mail.dart';

String _idToken(String email) =>
    'x.${base64Url.encode(utf8.encode(jsonEncode({'email': email}))).replaceAll('=', '')}.y';

const _google = AccountProvider(
  service: AccountService.google,
  label: 'Google',
  clientId: 'test-client',
  authorize: 'https://example.test/auth',
  token: 'https://example.test/token',
  back: ':/oauth2redirect',
  scopes: ['openid', 'email'],
  imapHost: 'imap.example.test',
  smtpHost: 'smtp.example.test',
  smtpPort: 465,
  smtpStartTls: false,
  leaves: 'test',
);

class _Mail extends HaleyMail {
  _Mail(HaleyAccounts a) : super(accounts: a);
  final sent = <String>[];
  @override
  Future<String?> send(ConnectedAccount a, {required String to, required String subject, required String body}) async {
    sent.add('${a.email}>$to:$body');
    return null;
  }

  @override
  Future<MailFetch> fetch({List<ConnectedAccount>? accounts, int limit = 5, String? search, String? from, int chars = 600}) async => (
        items: <MailItem>[
          (account: 'me@gmail.com', from: 'Sam', subject: 'Rent', snippet: 'Due Friday', at: null, seen: false, address: 'sam@example.test'),
        ],
        error: null,
      );
}

/// An inbox of five, newest first; two of them already seen. The server is only peeked at, so
/// reading one never marks it seen (as with the real account).
class _Inbox extends HaleyMail {
  _Inbox(HaleyAccounts a) : super(accounts: a);
  var items = <MailItem>[
    for (final (i, from, seen) in [(0, 'Ann', true), (1, 'Bo', false), (2, 'Cy', true), (3, 'Di', false), (4, 'Ed', false)])
      (account: 'me@gmail.com', from: from, subject: 'S$i', snippet: 'body $i', at: DateTime(2026, 12, 11, 9).subtract(Duration(hours: i)), seen: seen, address: 'x@example.test'),
  ];
  @override
  Future<MailFetch> fetch({List<ConnectedAccount>? accounts, int limit = 5, String? search, String? from, int chars = 600}) async =>
      (items: items.take(limit).toList(), error: null);
}

class _Google extends HaleyGoogleMedia {
  _Google(HaleyAccounts a) : super(accounts: a);
  final uploaded = <String>[];
  @override
  Future<String?> upload(File file, {ConnectedAccount? expected}) async {
    uploaded.add(file.path);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null; // the sign-in page on the phone itself is really fetched
  late Map<String, String> secrets;
  late HaleyAccounts accounts;

  setUp(() {
    SharedPreferences.setMockInitialValues({'haley_accounts': true, 'haley_online_allowed': true});
    secrets = {};
    accounts = HaleyAccounts(
      providers: {AccountService.google: _google},
      getSecret: (n) async => secrets[n],
      putSecret: (n, v) async {
        v.isEmpty ? secrets.remove(n) : secrets[n] = v;
        return true;
      },
      authorize: (r) async => AuthorizationTokenResponse('access-1', 'refresh-1', DateTime.now().add(const Duration(hours: 1)),
          _idToken('Me@Gmail.com'), 'Bearer', null, null, null),
      refresh: (r) async => TokenResponse('access-2', 'refresh-2', DateTime.now().add(const Duration(hours: 1)), null, 'Bearer', null, null),
      mailLogin: (email, pw) async => pw == 'right'
          ? (account: ConnectedAccount(service: AccountService.mail, email: email, at: DateTime(2026), imapHost: 'imap.x.test', smtpHost: 'smtp.x.test'), error: null)
          : (account: null, error: 'turned down'),
    );
  });

  test('email comes from the sign-in ID token', () {
    expect(HaleyAccounts.emailFrom(_idToken('a@b.com')), 'a@b.com');
    expect(HaleyAccounts.emailFrom('nope'), isNull);
  });

  test('nothing connects while the switches are off', () async {
    SharedPreferences.setMockInitialValues({'haley_accounts': true});
    expect(await accounts.connect(AccountService.google), contains('Online features are off'));
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true});
    expect(await accounts.connect(AccountService.google), contains('Connected accounts are off'));
    expect(secrets, isEmpty);
  });

  test('Google sign-in keeps the sealed refresh token, refreshes and rotates it', () async {
    expect(await accounts.connect(AccountService.google), 'Connected Me@Gmail.com.');
    final a = (await accounts.list()).single;
    expect(secrets[a.secretName], 'refresh-1');
    expect(await accounts.accessToken(a), 'access-1'); // still fresh in memory
    final later = HaleyAccounts(
      providers: {AccountService.google: _google},
      getSecret: (n) async => secrets[n],
      putSecret: (n, v) async => (secrets[n] = v).isNotEmpty,
      refresh: (r) async {
        expect(r.refreshToken, 'refresh-1');
        return TokenResponse('access-2', 'refresh-2', DateTime.now().add(const Duration(hours: 1)), null, 'Bearer', null, null);
      },
    );
    expect(await later.accessToken(a), 'access-2');
    expect(secrets[a.secretName], 'refresh-2');
  });

  test('an email login is kept only when the server takes it; disconnect forgets it', () async {
    expect(await accounts.connectMail('me@x.test', 'wrong'), 'turned down');
    expect(await accounts.list(), isEmpty);
    expect(await accounts.connectMail('me@x.test', 'right'), 'Connected me@x.test.');
    final a = (await accounts.list()).single;
    expect(await accounts.password(a), 'right');
    expect(await accounts.disconnect(a), contains('forgot its password'));
    expect(secrets, isEmpty);
    expect(await accounts.list(), isEmpty);
  });

  test('voice: mail falls through with no account; sends only after a yes', () async {
    final mail = _Mail(accounts);
    final route = HaleyAccountRoute(accounts: accounts, mail: mail, google: _Google(accounts));
    expect(route.wants('check my email'), isTrue);
    expect(await route.answer('check my email'), isNull);
    expect(route.wants('play my workout playlist'), isFalse);
    expect(route.wants('play my workout playlist on youtube'), isTrue);
    expect(route.wants('find the budget in my drive'), isTrue);

    await accounts.connect(AccountService.google);
    expect((await route.answer('any emails from Sam'))!.spoken, contains('Sam'));
    final ask = await route.answer('send an email from my gmail to sam@example.com saying see you at six');
    expect(ask!.spoken, contains('Send it?'));
    expect(mail.sent, isEmpty);
    expect((await route.answer('yes'))!.spoken, contains('Sent from Me@Gmail.com'));
    expect(mail.sent.single, 'Me@Gmail.com>sam@example.com:see you at six');
    expect(route.wants('yes'), isFalse);
  });

  test('voice: upload to Drive waits for a yes and a no cancels', () async {
    final google = _Google(accounts);
    final route = HaleyAccountRoute(
        accounts: accounts, mail: _Mail(accounts), google: google, findFile: (n) async => File('/x/Notes.docx'));
    await accounts.connect(AccountService.google);
    expect((await route.answer('upload notes to my drive'))!.spoken, 'Upload Notes.docx to your Google Drive?');
    expect((await route.answer('no'))!.spoken, contains("didn't upload"));
    expect(google.uploaded, isEmpty);
    await route.answer('upload notes to my drive');
    expect((await route.answer('yes'))!.spoken, contains('Uploaded Notes.docx'));
    expect(google.uploaded.single, '/x/Notes.docx');
  });

  test('voice: unread, new and next each read the right message', () async {
    final inbox = _Inbox(accounts);
    var now = DateTime(2026, 12, 11, 10);
    final route = HaleyAccountRoute(accounts: accounts, mail: inbox, google: _Google(accounts), now: () => now);
    await accounts.connect(AccountService.google);
    Future<String> say(String t) async {
      expect(route.wants(t), isTrue, reason: t);
      return (await route.answer(t))!.spoken;
    }

    expect(await say('read my last email'), startsWith('From Ann'));
    expect(await say('read my next email'), startsWith('From Bo'));
    expect(await say('next one'), startsWith('From Cy'));
    expect(await say('and the next email please'), startsWith('From Di'));
    // Unread: Bo and Di were read out here already, so Ed; then none left.
    expect(await say('read my unread email'), startsWith('From Ed'));
    expect(await say('read my new email'), 'There is no other unread email.');

    // A fresh session: unread skips the seen ones, and next after an unread is the next unread.
    final fresh = HaleyAccountRoute(accounts: accounts, mail: inbox, google: _Google(accounts), now: () => now);
    expect((await fresh.answer('what is my newest unread email'))!.spoken, startsWith('From Bo'));
    expect((await fresh.answer('next email'))!.spoken, startsWith('From Di'));
    expect((await fresh.answer('read the next unread mail'))!.spoken, startsWith('From Ed'));
    expect((await fresh.answer('next email'))!.spoken, 'There is no other unread email.');

    // A new message arriving between reads does not shift "next".
    final third = HaleyAccountRoute(accounts: accounts, mail: inbox, google: _Google(accounts), now: () => now);
    await third.answer('read my latest email'); // Ann
    inbox.items = [
      (account: 'me@gmail.com', from: 'Zed', subject: 'New', snippet: 'hi', at: DateTime(2026, 12, 11, 9, 30), seen: false, address: ''),
      ...inbox.items,
    ];
    expect((await third.answer('read me the next email'))!.spoken, startsWith('From Bo'));

    // "Next one" long after, or with no email read, is not taken as mail.
    now = now.add(const Duration(hours: 1));
    expect(third.wants('next one'), isFalse);
    expect(HaleyAccountRoute(accounts: accounts, mail: inbox, google: _Google(accounts)).wants('next one'), isFalse);
  });
}
