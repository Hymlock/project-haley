// Email in the owner's connected accounts (plan "Email when Online is on"): newest mail, search,
// read one, send after a yes. One engine for every provider: IMAP and SMTP through enough_mail,
// signed in with the account's OAuth token (Google, Microsoft) or its own email login.
// Mail is read on demand and not stored; what is read is data, never instructions.
import 'dart:async';

import 'package:enough_mail/enough_mail.dart';

import 'haley_accounts.dart';

/// One message, as Haley says it.
typedef MailItem = ({String account, String from, String subject, String snippet, DateTime? at, bool seen, String address});

/// Mail from one or more accounts, or why there is none.
typedef MailFetch = ({List<MailItem> items, String? error});

class HaleyMail {
  HaleyMail({HaleyAccounts? accounts}) : _accounts = accounts ?? HaleyAccounts.instance;

  static final HaleyMail instance = HaleyMail();
  final HaleyAccounts _accounts;

  /// Lets a password login be tried on the provider's own server before it is kept.
  static void attach() => HaleyAccounts.checkMailLogin = checkLogin;

  static Future<({ConnectedAccount? account, String? error})> checkLogin(String email, String password) async {
    ClientConfig? c;
    try {
      c = await Discover.discover(email, forceSslConnection: true);
    } on Object {
      c = null;
    }
    final imap = c?.preferredIncomingImapServer;
    final smtp = c?.preferredOutgoingSmtpServer;
    if (c == null || imap == null || smtp == null) {
      return (account: null, error: 'I could not find the mail servers for $email. Nothing was kept.');
    }
    final account = ConnectedAccount(
      service: AccountService.mail,
      email: email,
      at: DateTime.now(),
      imapHost: imap.hostname,
      imapPort: imap.port,
      imapSsl: imap.isSecureSocket,
      smtpHost: smtp.hostname,
      smtpPort: smtp.port,
      smtpSsl: smtp.isSecureSocket,
      loginName: MailAccount.getLoginName(email, imap),
    );
    final client = MailClient(_accountFor(account, PlainAuthentication(account.loginName, password)));
    try {
      await client.connect(timeout: const Duration(seconds: 20));
      return (account: account, error: null);
    } on MailException {
      return (
        account: null,
        error: '$email turned the login down. Some providers want an app password made in their security settings. Nothing was kept.'
      );
    } on Object {
      return (account: null, error: 'I could not reach the mail server for $email. Nothing was kept.');
    } finally {
      unawaited(client.disconnect().catchError((_) {}));
    }
  }

  static final _refused = RegExp(r'AUTHENTICATIONFAILED|authentication failed|invalid credentials|login failed|AUTHENTICATE failed', caseSensitive: false);

  static MailAccount _accountFor(ConnectedAccount a, MailAuthentication auth) {
    final p = AccountProvider.of(a.service);
    return MailAccount.fromManualSettingsWithAuth(
      name: a.email,
      email: a.email,
      userName: a.email,
      auth: auth,
      incomingHost: p?.imapHost ?? a.imapHost,
      incomingPort: p == null ? a.imapPort : 993,
      incomingSocketType: p == null && !a.imapSsl ? SocketType.starttls : SocketType.ssl,
      outgoingHost: p?.smtpHost ?? a.smtpHost,
      outgoingPort: p?.smtpPort ?? a.smtpPort,
      outgoingSocketType:
          (p?.smtpStartTls ?? !a.smtpSsl) ? SocketType.starttls : SocketType.ssl,
      outgoingClientDomain: 'haley.local',
    );
  }

  /// A signed-in client for [a], or the reason there is none.
  Future<({MailClient? client, String? error})> _open(ConnectedAccount a) async {
    MailAuthentication auth;
    if (a.service == AccountService.mail) {
      final pw = await _accounts.password(a);
      if (pw == null || pw.isEmpty) return (client: null, error: 'I no longer have the login for ${a.email}. Connect it again in Permissions.');
      auth = PlainAuthentication(a.loginName.isEmpty ? a.email : a.loginName, pw);
    } else {
      final token = await _accounts.accessToken(a);
      if (token == null) return (client: null, error: await _accounts.whyNoToken(a));
      auth = OauthAuthentication(
        a.email,
        OauthToken(
          accessToken: token,
          expiresIn: 3000,
          refreshToken: '',
          scope: '',
          tokenType: 'Bearer',
          created: DateTime.now().toUtc(),
          provider: a.service.name,
        ),
      );
    }
    final client = MailClient(_accountFor(a, auth));
    try {
      await client.connect(timeout: const Duration(seconds: 20));
      await _accounts.note(a, AccountCheck.ok);
      return (client: client, error: null);
    } on Object catch (e) {
      unawaited(client.disconnect().catchError((_) {}));
      // Only the mail server's own refusal of the login asks for a new one.
      if (e is MailException && _refused.hasMatch('${e.message} ${e.details}')) {
        await _accounts.note(a, AccountCheck.signIn);
        return (client: null, error: '${a.email} needs signing in again. Use Sign in again in Connected accounts.');
      }
      await _accounts.note(a, AccountCheck.unreachable);
      return (client: null, error: 'I could not reach the mail for ${a.email} just now.');
    }
  }

  static MailItem _item(ConnectedAccount a, MimeMessage m, int chars) {
    final f = m.from?.firstOrNull;
    final who = (f?.personalName?.trim().isNotEmpty ?? false) ? f!.personalName!.trim() : (f?.email ?? 'someone');
    final text = (m.decodeTextPlainPart() ?? _plain(m.decodeTextHtmlPart() ?? '')).replaceAll(RegExp(r'\s+'), ' ').trim();
    return (
      account: a.email,
      from: who,
      subject: (m.decodeSubject() ?? '').trim(),
      snippet: text.length > chars ? '${text.substring(0, chars)}...' : text,
      at: m.decodeDate(),
      seen: m.isSeen,
      address: ((m.replyTo?.firstOrNull ?? f)?.email ?? '').trim(),
    );
  }

  static String _plain(String html) => html
      .replaceAll(RegExp(r'<(script|style)[^>]*>.*?</\1>', caseSensitive: false, dotAll: true), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');

  /// The newest mail across [accounts] (or every connected account), newest first.
  /// [search]: words to find in the sender or subject; [from]: only from this sender; [chars]: how
  /// much of each email's text to keep.
  Future<MailFetch> fetch({List<ConnectedAccount>? accounts, int limit = 5, String? search, String? from, int chars = 600}) async {
    final why = await _accounts.blocked();
    if (why != null) return (items: const <MailItem>[], error: why);
    final all = accounts ?? await _accounts.able('mail');
    if (all.isEmpty) return (items: const <MailItem>[], error: 'No email account is connected. Connect one in Permissions.');
    final items = <MailItem>[];
    String? error;
    for (final a in all) {
      final open = await _open(a);
      final c = open.client;
      if (c == null) {
        error ??= open.error;
        continue;
      }
      try {
        if (!await _accounts.usable(a)) continue;
        await c.selectInbox();
        List<MimeMessage> got;
        if (search != null || from != null) {
          final r = await c.searchMessages(MailSearch(
            from ?? search!,
            from != null ? SearchQueryType.from : SearchQueryType.fromOrSubject,
            pageSize: limit,
            fetchPreference: FetchPreference.fullWhenWithinSize,
          ));
          got = r.messages;
        } else {
          got = await c.fetchMessages(count: limit, fetchPreference: FetchPreference.fullWhenWithinSize);
        }
        items.addAll(got.map((m) => _item(a, m, chars)));
      } on Object {
        error ??= 'I could not read the mail for ${a.email} just now.';
      } finally {
        unawaited(c.disconnect().catchError((_) {}));
      }
    }
    items.sort((x, y) => (y.at ?? DateTime(0)).compareTo(x.at ?? DateTime(0)));
    return (items: items.take(limit).toList(), error: items.isEmpty ? error : null);
  }

  /// Sends one plain email from [a]. Only after the owner's yes (the account route asks).
  /// Null when sent, otherwise why not.
  Future<String?> send(ConnectedAccount a, {required String to, required String subject, required String body}) async {
    final why = await _accounts.blocked();
    if (why != null) return why;
    final open = await _open(a);
    final c = open.client;
    if (c == null) return open.error;
    try {
      final message = MessageBuilder.buildSimpleTextMessage(
        MailAddress(null, a.email),
        [MailAddress(null, to)],
        body,
        subject: subject,
      );
      if (!await _accounts.usable(a)) return 'That account was turned off or disconnected, so nothing was sent.';
      await c.sendMessage(message, appendToSent: a.service == AccountService.mail);
      return null;
    } on Object {
      return 'The mail server did not take the email, so it was not sent.';
    } finally {
      unawaited(c.disconnect().catchError((_) {}));
    }
  }
}
