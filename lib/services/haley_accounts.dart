// Connected accounts (plan "Connected accounts", owner yes Dec 10): Google (Gmail, Drive and
// YouTube), Microsoft (Outlook, Hotmail and Live mail) and any other email account.
//
// Signing in works like any other app: Google's and Microsoft's own sign-in and permission page
// opens in the phone's browser (AppAuth with PKCE, flutter_appauth) and comes back to Haley.
// Haley never sees those passwords. Other email providers use their normal email login, which
// Haley checks against the provider's own mail server before keeping it.
//
// Tokens and mail passwords are sealed by HaleySecrets (Android Keystore), never in plain
// preferences, logs or backups. Nothing here runs unless the owner turned on both "Online
// features" and "Connected accounts". Sending, uploading and deleting are asked separately (the
// account route reads them back and waits for a yes).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:url_launcher/url_launcher.dart';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'haley_account_keys.dart';
import 'haley_secrets.dart';

enum AccountService { google, microsoft, mail }

/// One way to sign in: who runs it, its sign-in endpoints, what it asks for, and what leaves the
/// phone when it is used.
final class AccountProvider {
  const AccountProvider({
    required this.service,
    required this.label,
    required this.clientId,
    required this.authorize,
    required this.token,
    required this.back,
    required this.scopes,
    required this.imapHost,
    required this.smtpHost,
    required this.smtpPort,
    required this.smtpStartTls,
    required this.leaves,
    this.revoke,
  });

  final AccountService service;
  final String label, clientId, authorize, token, imapHost, smtpHost;

  /// The sign-in page's way back, after the app's own id.
  final String back;
  String get redirect => '${HaleyAccountKeys.package}$back';
  final String? revoke;
  final int smtpPort;
  final bool smtpStartTls;
  final List<String> scopes;

  /// Said when the owner asks what this account shares.
  final String leaves;

  bool get ready => clientId.trim().isNotEmpty;

  static const google = AccountProvider(
    service: AccountService.google,
    label: 'Google',
    clientId: HaleyAccountKeys.google,
    authorize: 'https://accounts.google.com/o/oauth2/v2/auth',
    token: 'https://oauth2.googleapis.com/token',
    revoke: 'https://oauth2.googleapis.com/revoke',
    back: ':/oauth2redirect',
    scopes: [
      'openid',
      'email',
      'https://mail.google.com/',
      'https://www.googleapis.com/auth/drive',
      'https://www.googleapis.com/auth/youtube.readonly',
    ],
    imapHost: 'imap.gmail.com',
    smtpHost: 'smtp.gmail.com',
    smtpPort: 465,
    smtpStartTls: false,
    leaves: 'your search words and file names go to Google when you ask about Gmail, Drive or YouTube, '
        'and an email or file goes only after your yes',
  );

  static const microsoft = AccountProvider(
    service: AccountService.microsoft,
    label: 'Microsoft',
    clientId: HaleyAccountKeys.microsoft,
    authorize: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/authorize',
    token: 'https://login.microsoftonline.com/consumers/oauth2/v2.0/token',
    back: '://auth',
    scopes: [
      'openid',
      'email',
      'offline_access',
      'https://outlook.office.com/IMAP.AccessAsUser.All',
      'https://outlook.office.com/SMTP.Send',
    ],
    imapHost: 'outlook.office365.com',
    smtpHost: 'smtp-mail.outlook.com',
    smtpPort: 587,
    smtpStartTls: true,
    leaves: 'your search words go to Microsoft when you ask about your Outlook mail, and an email goes only after your yes',
  );

  static AccountProvider? of(AccountService s) => switch (s) {
        AccountService.google => google,
        AccountService.microsoft => microsoft,
        AccountService.mail => null,
      };
}

/// A signed-in account. Holds no secret: the token or password is sealed under [secretName].
final class ConnectedAccount {
  const ConnectedAccount({
    required this.service,
    required this.email,
    required this.at,
    this.subject = '',
    this.slot = '',
    this.imapHost = '',
    this.imapPort = 993,
    this.imapSsl = true,
    this.smtpHost = '',
    this.smtpPort = 465,
    this.smtpSsl = true,
    this.loginName = '',
  });

  final AccountService service;
  final String email;

  /// When it was signed in: a later sign-in of the same address is another one.
  final DateTime at;

  /// The service's own lasting id for the account (issuer, tenant and subject), once it gave one.
  final String subject;

  /// Names this one sign-in's own place in the key store, so signing in again never writes over
  /// the one before it. Empty for sign-ins kept before this was added.
  final String slot;

  /// The same account as [b]: by the service's own id when both have one, else by address.
  bool sameAs(ConnectedAccount b) => service == b.service &&
      (subject.isNotEmpty && b.subject.isNotEmpty ? subject == b.subject : email.toLowerCase() == b.email.toLowerCase());

  // A password login's servers, as the provider published them (empty for Google and Microsoft).
  final String imapHost, smtpHost, loginName;
  final int imapPort, smtpPort;
  final bool imapSsl, smtpSsl;

  String get secretName => 'account_${service.name}_${email.toLowerCase()}${slot.isEmpty ? '' : '_$slot'}';

  /// This account as a new sign-in, with a place of its own.
  ConnectedAccount fresh() => ConnectedAccount(
      service: service, email: email, at: at, subject: subject, slot: sha256.convert(List.generate(16, (_) => _random.nextInt(256))).toString().substring(0, 12),
      imapHost: imapHost, imapPort: imapPort, imapSsl: imapSsl, smtpHost: smtpHost, smtpPort: smtpPort, smtpSsl: smtpSsl, loginName: loginName);

  static final _random = Random.secure();

  /// "Gmail", "Outlook" or the mail domain, for speech.
  String get label => switch (service) {
        AccountService.google => 'Google',
        AccountService.microsoft => 'Microsoft',
        AccountService.mail => email.contains('@') ? email.split('@').last : 'email',
      };

  Map<String, Object?> toJson() => {
        'service': service.name,
        'email': email,
        'at': at.toIso8601String(),
        if (subject.isNotEmpty) 'subject': subject,
        if (slot.isNotEmpty) 'slot': slot,
        if (service == AccountService.mail) ...{
          'imapHost': imapHost,
          'imapPort': imapPort,
          'imapSsl': imapSsl,
          'smtpHost': smtpHost,
          'smtpPort': smtpPort,
          'smtpSsl': smtpSsl,
          'loginName': loginName,
        },
      };

  static ConnectedAccount? fromJson(Object? j) {
    if (j is! Map) return null;
    final service = AccountService.values.where((s) => s.name == j['service']).firstOrNull;
    final email = '${j['email'] ?? ''}';
    if (service == null || email.isEmpty) return null;
    return ConnectedAccount(
      service: service,
      email: email,
      at: DateTime.tryParse('${j['at']}') ?? DateTime.fromMillisecondsSinceEpoch(0),
      subject: '${j['subject'] ?? ''}',
      slot: '${j['slot'] ?? ''}',
      imapHost: '${j['imapHost'] ?? ''}',
      imapPort: (j['imapPort'] as num?)?.toInt() ?? 993,
      imapSsl: j['imapSsl'] != false,
      smtpHost: '${j['smtpHost'] ?? ''}',
      smtpPort: (j['smtpPort'] as num?)?.toInt() ?? 465,
      smtpSsl: j['smtpSsl'] != false,
      loginName: '${j['loginName'] ?? ''}',
    );
  }
}

/// What the last use of an account found. Only the service turning the sign-in down means it
/// must sign in again; being offline or slow never does.
enum AccountCheck { ok, signIn, unreachable }

typedef AccountHealth = ({AccountCheck check, DateTime at});

typedef AuthorizeFn = Future<AuthorizationTokenResponse> Function(AuthorizationTokenRequest request);

/// Sign-in that comes back to a page Haley serves on the phone itself (RFC 8252, 7.3), for
/// phones whose browser will not hand the reply to the app: on the owner's phone Chrome would
/// not open Haley's own return address, so Microsoft's page never came back (Dec 10). Haley
/// listens on 127.0.0.1 only, on a port picked for this one sign-in, takes the one-time code
/// from the browser, and trades it for the tokens herself, with PKCE. Nothing but the browser
/// on this phone can reach that page, and a reply with the wrong state is refused.
class LoopbackSignIn {
  LoopbackSignIn({this.open, this.post, this.wait = const Duration(minutes: 5), this.extra = const {}, this.issuer, this.saysWho = false, this.back, this.arrived})
      : assert(back == null || arrived != null);

  /// Where the service sends the browser when that is Haley's own site: Android hands the address
  /// to the app ([arrived]) and no page is served here.
  final Uri? back;
  // Register only for the lifetime of this attempt. Returning true authorizes
  // the originating Android surface to resume, even for a user cancellation.
  final void Function() Function(bool Function(Uri))? arrived;

  /// Sent with the page and with the trade, such as the one service the sign-in is for.
  final Map<String, String> extra;

  /// Who must have answered, where that is known. [saysWho]: the service promised to say, so an
  /// answer without it is refused too.
  final String? issuer;
  final bool saysWho;

  /// Opens the sign-in page; the phone's browser by default.
  final Future<bool> Function(Uri page)? open;
  final Future<http.Response> Function(Uri url, Map<String, String> form)? post;
  final Duration wait;

  static String _random(int bytes) {
    final r = Random.secure();
    return base64UrlEncode([for (var i = 0; i < bytes; i++) r.nextInt(256)]).replaceAll('=', '');
  }

  Future<AuthorizationTokenResponse> run(AuthorizationTokenRequest q) async {
    final server = back == null ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0) : null;
    void Function()? unlink;
    try {
      final redirect = back?.toString() ?? 'http://localhost:${server!.port}';
      final verifier = _random(48), state = _random(16);
      final challenge = base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
      final page = Uri.parse(q.serviceConfiguration!.authorizationEndpoint).replace(queryParameters: {
        'client_id': q.clientId,
        'response_type': 'code',
        'redirect_uri': redirect,
        'scope': (q.scopes ?? const <String>[]).join(' '),
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        if ((q.promptValues ?? const <String>[]).isNotEmpty) 'prompt': q.promptValues!.first,
        ...extra,
      });
      final answer = Completer<Uri>();
      bool known(Map<String, String> p) => issuer == null || (p['iss'] == null ? !saysWho : p['iss'] == issuer);
      unlink = arrived?.call((u) {
        if (answer.isCompleted || back == null || u.scheme != 'https' || u.hasFragment ||
            u.authority != back!.authority || u.path != back!.path) return false;
        final fields = u.queryParametersAll;
        if (fields.values.any((values) => values.length != 1)) return false;
        final params = u.queryParameters;
        if (params['state'] != state ||
            ((params['code'] ?? '').isNotEmpty == (params['error'] ?? '').isNotEmpty)) return false;
        // Complete matching errors too so take() can reject a bad issuer
        // immediately, without a token exchange or a foreground handoff.
        answer.complete(u);
        return known(params);
      });
      String take(Map<String, String> p) {
        if (!known(p)) throw PlatformException(code: 'the answer came from somewhere else');
        if ((p['code'] ?? '').isEmpty) throw PlatformException(code: _plain(p['error'], p['error_description']));
        return p['code']!;
      }

      final opened = await (open?.call(page) ?? launchUrl(page, mode: LaunchMode.externalApplication));
      if (!opened) throw PlatformException(code: 'no browser');
      String? code;
      if (server == null) {
        code = take((await answer.future.timeout(wait, onTimeout: () => throw PlatformException(code: 'it took too long'))).queryParameters);
      }
      await for (final r in server?.timeout(wait, onTimeout: (s) => s.close()) ?? const Stream<HttpRequest>.empty()) {
        final p = r.uri.queryParameters;
        final ours = r.uri.path == '/' && p['state'] == state;
        final ok = ours && known(p) && (p['code'] ?? '').isNotEmpty;
        r.response
          ..statusCode = ours ? 200 : 404
          ..headers.contentType = ContentType.html
          // The one-time code is not left in the address bar or the browser's cache.
          ..headers.set('Cache-Control', 'no-store')
          ..write('<!doctype html><meta name="viewport" content="width=device-width"><script>history.replaceState(null,"","/done")</script><body style="font-family:sans-serif;padding:2em">'
              '${ok ? '<h2>Almost done.</h2><p>Go back to Haley to finish.</p>' : ours ? '<h2>Sign-in did not finish.</h2><p>Go back to Haley and try again.</p>' : ''}</body>');
        await r.response.close();
        if (!ours) continue;
        code = take(p);
        break;
      }
      if (code == null) throw PlatformException(code: 'it took too long');
      final form = {
        'client_id': q.clientId,
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirect,
        'code_verifier': verifier,
        'scope': (q.scopes ?? const <String>[]).join(' '),
        ...extra,
      };
      final url = Uri.parse(q.serviceConfiguration!.tokenEndpoint);
      final got = await (post?.call(url, form) ?? http.post(url, body: form)).timeout(const Duration(seconds: 30));
      final j = jsonDecode(got.body);
      if (got.statusCode != 200 || j is! Map) {
        throw PlatformException(code: _plain(j is Map ? '${j['error']}' : 'error ${got.statusCode}', j is Map ? '${j['error_description'] ?? ''}' : null));
      }
      final secs = j['expires_in'] is num ? (j['expires_in'] as num).toInt() : int.tryParse('${j['expires_in']}') ?? 3000;
      return AuthorizationTokenResponse(j['access_token'] as String?, j['refresh_token'] as String?, DateTime.now().add(Duration(seconds: secs)),
          j['id_token'] as String?, j['token_type'] as String?, '${j['scope'] ?? ''}'.split(' '), null, null);
    } finally {
      unlink?.call();
      await server?.close(force: true);
    }
  }

  /// The service's error in plain words, without its long codes.
  static String _plain(String? error, String? detail) {
    final d = (detail ?? '').split(RegExp(r'[\r\n]')).first.replaceFirst(RegExp(r'^AADSTS\d+:\s*'), '').trim();
    return switch (error) {
      'access_denied' => 'it was declined on the sign-in page',
      'invalid_client' || 'unauthorized_client' => 'the service did not accept Haley\'s app registration${d.isEmpty ? '' : ': $d'}',
      'invalid_request' || 'invalid_grant' => d.isEmpty ? 'the service refused the request' : d,
      _ => d.isNotEmpty ? d : (error ?? 'no reply'),
    };
  }
}
typedef RefreshFn = Future<TokenResponse> Function(TokenRequest request);
typedef SecretGet = Future<String?> Function(String name);
typedef SecretPut = Future<bool> Function(String name, String value);

/// What a password login found: the servers, or why it could not sign in.
typedef MailLogin = Future<({ConnectedAccount? account, String? error})> Function(String email, String password);

class HaleyAccounts {
  HaleyAccounts({
    AuthorizeFn? authorize,
    RefreshFn? refresh,
    SecretGet? getSecret,
    SecretPut? putSecret,
    Future<SharedPreferences> Function()? prefs,
    this.mailLogin,
    this.web,
    Map<AccountService, AccountProvider>? providers,
    DateTime Function()? now,
  })  : _authorize = authorize ?? const FlutterAppAuth().authorizeAndExchangeCode,
        _loopback = authorize ?? LoopbackSignIn().run,
        _given = authorize != null,
        _refresh = refresh ?? const FlutterAppAuth().token,
        _get = getSecret ?? HaleySecrets.get,
        _put = putSecret ?? HaleySecrets.put,
        _prefs = prefs ?? SharedPreferences.getInstance,
        _providers = providers,
        _now = now ?? DateTime.now;

  static HaleyAccounts instance = HaleyAccounts();
  static const keyOn = 'haley_accounts';
  static const _listKey = 'haley_accounts_list';
  static const _healthKey = 'haley_accounts_health';
  static const _eraseKey = 'haley_accounts_erase';
  static const onlineKey = 'haley_online_allowed';

  final AuthorizeFn _authorize;
  final AuthorizeFn _loopback;
  final bool _given;
  final RefreshFn _refresh;
  final SecretGet _get;
  final SecretPut _put;
  final Future<SharedPreferences> Function() _prefs;
  /// Injected for tests; otherwise [checkMailLogin].
  final MailLogin? mailLogin;
  final http.Client? web;
  final DateTime Function() _now;
  final Map<AccountService, AccountProvider>? _providers;

  AccountProvider? _of(AccountService s) => _providers?[s] ?? AccountProvider.of(s);

  /// Access tokens held in memory only, until a minute before they run out.
  final Map<String, ({String token, DateTime until, DateTime at})> _live = {};

  /// Set by the mail engine (HaleyMail) so a password login is checked on the real server.
  static MailLogin? checkMailLogin;

  // Older releases stored an Android-account marker, not a refresh token.
  static const _legacyGoogle = "phone:";

  final _changes = StreamController<void>.broadcast(sync: true);
  Stream<void> get changes => _changes.stream;
  static const _contextKey = 'haley_account_context_generation';

  Future<void> _invalidate() async {
    _changes.add(null);
    await (await _prefs()).setString(_contextKey, DateTime.now().microsecondsSinceEpoch.toString()
        + Random.secure().nextInt(1 << 30).toString());
  }

  Future<String> contextGeneration() async {
    final prefs = await _prefs();
    await prefs.reload();
    return [prefs.getString(_contextKey), prefs.getBool(keyOn), prefs.getBool(onlineKey)].join(':');
  }

  Future<bool> on() async => (await _prefs()).getBool(keyOn) ?? false;

  /// The Online features switch, which every account also needs.
  Future<bool> online() async => (await _prefs()).getBool(onlineKey) ?? false;

  Future<void> setOn(bool on) async {
    await (await _prefs()).setBool(keyOn, on);
    await _invalidate();
  }

  /// Null when accounts may be used now, otherwise the reason to say.
  Future<String?> blocked() async {
    final p = await _prefs();
    await p.reload();
    if (!(p.getBool(keyOn) ?? false)) {
      return 'Connected accounts are off. Turn on "Online accounts" in Connected accounts.';
    }
    if (!(p.getBool(onlineKey) ?? false)) {
      return 'Online features are off, so I did not reach your accounts. Turn on "Online features" in Permissions.';
    }
    return null;
  }

  Future<List<ConnectedAccount>> list() async {
    final p = await _prefs();
    final raw = p.getString(_listKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return [for (final j in jsonDecode(raw) as List) ?ConnectedAccount.fromJson(j)];
    } on FormatException {
      return const [];
    }
  }

  // The screen and the card each run their own copy of this class, so every change to what is
  // kept happens under one native lock (HaleyQueueLocks): checking that an account is still
  // connected and writing its sign-in are then one step.
  static const _locks = MethodChannel('haley/queue_locks');
  static final Map<String, Future<void>> _here = {};

  /// Off the phone (host tests) there is no second engine and no native lock. On the phone a
  /// missing lock stops the change instead.
  @visibleForTesting
  static bool oneEngine = !Platform.isAndroid;

  /// One at a time across the screen and the card, for other sign-ins too.
  Future<T> locked<T>(String name, Future<T> Function() job) => _locked(name, job);

  Future<T> _locked<T>(String name, Future<T> Function() job) async {
    final before = _here[name];
    final mine = Completer<void>();
    _here[name] = mine.future;
    await before;
    String? token;
    var native = true;
    try {
      for (var i = 0; token == null && native; i++) {
        try {
          token = await _locks.invokeMethod<String>('acquire', {'name': name});
        } on MissingPluginException {
          if (!oneEngine) throw TimeoutException('no account lock');
          native = false;
        } on PlatformException {
          throw TimeoutException('no account lock');
        }
        if (token == null && native) {
          if (i > 900) throw TimeoutException('accounts are busy');
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      return await job();
    } finally {
      try {
        if (token != null) await _locks.invokeMethod<bool>('release', {'name': name, 'token': token});
      } on Exception {
        // Still held natively: later changes say they are busy rather than run without it.
      }
      mine.complete();
      if (identical(_here[name], mine.future)) _here.remove(name);
    }
  }

  Future<T> _store<T>(Future<T> Function() job) => _locked('haley_accounts', () async {
        await (await _prefs()).reload(); // what the other engine wrote last
        return job();
      });

  /// A change that can wait for the next time when the lock is not to be had.
  Future<void> _tryStore(Future<void> Function() job) async {
    try {
      await _store(job);
    } on TimeoutException {
      // next time
    }
  }

  static const _busy = 'Your accounts are busy just now, so nothing was changed. Try again in a moment.';

  /// Erases a sign-in. One the key store would not erase is remembered and tried again.
  Future<bool> _erase(String secretName) async {
    final gone = await _put(secretName, '');
    final p = await _prefs();
    final left = {...?p.getStringList(_eraseKey)};
    if (gone ? left.remove(secretName) : left.add(secretName)) await p.setStringList(_eraseKey, [...left]);
    return gone;
  }

  /// Tries again to erase what could not be erased at a disconnect.
  Future<void> finishErasing() => _tryStore(() async {
        final kept = {for (final a in await list()) a.secretName};
        for (final name in (await _prefs()).getStringList(_eraseKey) ?? const <String>[]) {
          if (!kept.contains(name)) await _erase(name);
        }
      });

  /// What the last use of each account found, by [ConnectedAccount.secretName].
  Future<Map<String, AccountHealth>> health() async {
    final raw = (await _prefs()).getString(_healthKey);
    if (raw == null) return const {};
    try {
      return {
        for (final e in (jsonDecode(raw) as Map).entries)
          if (e.value case [final String check, final int at])
            '${e.key}': (
              check: AccountCheck.values.asNameMap()[check] ?? AccountCheck.ok,
              at: DateTime.fromMillisecondsSinceEpoch(at)
            ),
      };
    } on Object {
      return const {};
    }
  }

  /// Keeps what using [a] just found. A sign-in that was turned down stays turned down until it
  /// works again, so a later timeout does not hide it.
  Future<void> note(ConnectedAccount a, AccountCheck check) => _tryStore(() => _note(a, check));

  Future<void> _note(ConnectedAccount a, AccountCheck check) async {
    if (!await _current(a)) return;
    final all = {...await health()};
    if (check == AccountCheck.unreachable && all[a.secretName]?.check == AccountCheck.signIn) return;
    all[a.secretName] = (check: check, at: _now());
    await _saveHealth(all);
  }

  Future<void> _saveHealth(Map<String, AccountHealth> all) async => (await _prefs()).setString(
      _healthKey, jsonEncode({for (final e in all.entries) e.key: [e.value.check.name, e.value.at.millisecondsSinceEpoch]}));

  /// [a] is still connected with the very sign-in it was read with: not disconnected or signed in
  /// again since (the card and the screen each have their own copy of this class).
  Future<bool> _current(ConnectedAccount a) async {
    final p = await _prefs();
    await p.reload();
    return (await list()).any((b) => b.secretName == a.secretName && b.at == a.at);
  }

  /// [a] may be used at this moment: asked again right before something leaves the phone.
  Future<bool> usable(ConnectedAccount a) async => await blocked() == null && await _current(a);

  /// False when the phone did not write it down; what was there before then still counts.
  Future<bool> _save(List<ConnectedAccount> all) async {
    final p = await _prefs();
    if (await p.setString(_listKey, jsonEncode([for (final a in all) a.toJson()]))) return true;
    await p.reload();
    return false;
  }

  /// Puts [a] on the list in place of the same account's earlier sign-in. The earlier one is
  /// erased only once the list is written; if it can't be, it stays as it was and [a] goes.
  Future<bool> _keep(ConnectedAccount a) async {
    final all = await list();
    if (!await _save([for (final b in all) if (!b.sameAs(a)) b, a])) {
      await _erase(a.secretName);
      return false;
    }
    final old = [for (final b in all) if (b.sameAs(a) && b.secretName != a.secretName) b.secretName];
    for (final name in old) {
      _live.remove(name);
      await _erase(name);
    }
    if (old.isNotEmpty) await _saveHealth({...await health()}..removeWhere((k, _) => old.contains(k)));
    await _invalidate();
    return true;
  }

  /// The connected accounts that can do [needs]: mail (all of them), drive or youtube (Google).
  Future<List<ConnectedAccount>> able(String needs) async => [
        for (final a in await list())
          if (needs == 'mail' || a.service == AccountService.google) a,
      ];

  /// Opens the service's own sign-in page in the phone's browser and keeps the account when the
  /// owner finishes. [again]: the account being signed in again. If another one was picked on
  /// the page, nothing is kept until [addOther] says yes to adding that address; the first one
  /// stays as it was. [open]: shows Microsoft's page instead of the usual way, for the card.
  /// Returns what to say.
  Future<String> connect(AccountService service, {ConnectedAccount? again, Future<bool> Function(String email)? addOther, Future<bool> Function(Uri page)? open}) async {
    final why = await blocked();
    if (why != null) return why;
    final p = _of(service);
    if (p == null) return 'Email accounts other than Google and Microsoft sign in with their email and password.';
    if (!p.ready) {
      return '${p.label} sign-in is not set up in this build yet: it needs Haley\'s ${p.label} app registration.';
    }
    try {
      // Google uses AppAuth in the external browser with PKCE. Microsoft retains its existing loopback route.
      final r = await (service != AccountService.microsoft ? _authorize : open == null || _given ? _loopback : LoopbackSignIn(open: open).run)(AuthorizationTokenRequest(
        p.clientId,
        p.redirect,
        serviceConfiguration: AuthorizationServiceConfiguration(authorizationEndpoint: p.authorize, tokenEndpoint: p.token),
        scopes: p.scopes,
        additionalParameters: service == AccountService.google ? const {"access_type": "offline"} : null,
        // Google takes several prompt values (consent is what brings a refresh token there).
        // Microsoft takes exactly one: two gave "AADSTS90023: Unsupported 'prompt' value" on the
        // owner's phone (Dec 10), so its page asks which account and its own consent step follows.
        promptValues: service == AccountService.microsoft ? const ['select_account'] : const ['select_account', 'consent'],
      ));
      final refresh = r.refreshToken ?? '';
      final email = emailFrom(r.idToken);
      if (refresh.isEmpty || email == null) return '${p.label} did not finish signing in, so nothing was kept.';
      final a = ConnectedAccount(service: service, email: email, at: _now(), subject: subjectFrom(r.idToken)).fresh();
      final other = again != null && !a.sameAs(again);
      if (other && !(await addOther?.call(email) ?? false)) {
        return 'That was $email, not ${again.email}, so nothing changed.';
      }
      return await _store(() async {
        // Turned off while the page was open: the late answer is not kept.
        if (await blocked() case final off?) return '$off Nothing was connected.';
        if (!await _put(a.secretName, refresh)) {
          return 'I could not lock the ${p.label} sign-in in the phone\'s key store, so nothing was kept.';
        }
        if (!await _keep(a)) return 'The phone would not save $email, so nothing changed. Try again.';
        _hold(a, r);
        await _note(a, AccountCheck.ok);
        return other ? 'Added $email. ${again.email} still needs signing in.' : 'Connected $email.';
      });
    } on TimeoutException {
      return _busy;
    } on FlutterAppAuthUserCancelledException {
      return 'Sign-in was cancelled. Nothing was connected.';
    } on PlatformException catch (e) {
      return '${p.label} sign-in did not finish (${e.code}). Nothing was connected.';
    } on Exception {
      return '${p.label} sign-in did not finish: I could not reach ${p.label}. Nothing was connected.';
    }
  }

  /// A normal email login for any other provider: the servers are looked up from the address,
  /// the login is tried on the real server, and only then is the password sealed and kept.
  Future<String> connectMail(String email, String password) async {
    final why = await blocked();
    if (why != null) return why;
    final address = email.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(address) || password.isEmpty) {
      return 'That needs your full email address and its password.';
    }
    final login = mailLogin ?? checkMailLogin;
    if (login == null) return 'Email login is not ready yet. Try again in a moment.';
    final found = await login(address, password);
    final a = found.account?.fresh();
    if (a == null) return found.error ?? 'I could not sign in to $address. Nothing was kept.';
    try {
      return await _store(() async {
      if (await blocked() case final off?) return '$off Nothing was connected.';
      if (!await _put(a.secretName, password)) {
        return 'I could not lock the password in the phone\'s key store, so nothing was kept.';
      }
      if (!await _keep(a)) return 'The phone would not save $address, so nothing changed. Try again.';
      await _note(a, AccountCheck.ok);
      return 'Connected $address.';
      });
    } on TimeoutException {
      return _busy;
    }
  }

  /// The mail password of a password login, from the key store; null when [a] may not be used now.
  Future<String?> password(ConnectedAccount a) async =>
      a.service == AccountService.mail ? _whileUsable(a, await _get(a.secretName)) : null;

  Future<String?> _whileUsable(ConnectedAccount a, String? secret) async => await usable(a) ? secret : null;

  /// A fresh access token for a Google or Microsoft account, or null: switched off, signed out,
  /// or not to be had now, which [health] then says.
  Future<String?> accessToken(ConnectedAccount a) async {
    // Asked each time, also for a token already held: the other engine may have switched the
    // accounts off or disconnected this one.
    if (!await usable(a)) return null;
    final held = _live[a.secretName];
    if (held != null && held.at == a.at && _now().isBefore(held.until)) return held.token;
    // One refresh at a time for each account: a second one could spend a sign-in the first replaced.
    return _refreshing[a.secretName] ??= _locked('account-${sha256.convert(utf8.encode(a.secretName)).toString().substring(0, 24)}', () => _accessToken(a))
        .onError<TimeoutException>((_, _) => null)
        .whenComplete(() {
      _refreshing.remove(a.secretName); // not returned: it would wait for itself
    });
  }

  final Map<String, Future<String?>> _refreshing = {};

  Future<String?> _accessToken(ConnectedAccount a) async {
    if (!await usable(a)) return null; // after the wait for the lock
    final p = _of(a.service);
    if (p == null || !p.ready) return null;
    final refresh = await _get(a.secretName);
    if (!await usable(a)) return null; // switched off or disconnected while it was read
    if (refresh == null || refresh.isEmpty) {
      await note(a, AccountCheck.signIn);
      return null;
    }
    if (a.service == AccountService.google && refresh.startsWith(_legacyGoogle)) {
      // Do not send the marker or delete this account. Only a completed new sign-in replaces it.
      if ((await health())[a.secretName]?.check != AccountCheck.signIn) {
        await note(a, AccountCheck.signIn);
      }
      return null;
    }
    try {
      final r = await _refresh(TokenRequest(
        p.clientId,
        p.redirect,
        refreshToken: refresh,
        scopes: p.scopes,
        serviceConfiguration: AuthorizationServiceConfiguration(authorizationEndpoint: p.authorize, tokenEndpoint: p.token),
      ));
      return await _store(() async {
        // Disconnected or signed in again meanwhile: this late answer must not bring it back.
        if (!await _current(a)) return null;
        // Microsoft hands out a new refresh token each time; the old one stops working later.
        final next = r.refreshToken;
        if (next != null && next.isNotEmpty && next != refresh && !await _put(a.secretName, next)) {
          // The new sign-in could not be locked away and the old one may be spent: say so now.
          _live.remove(a.secretName);
          await _note(a, AccountCheck.signIn);
          return null;
        }
        await _note(a, AccountCheck.ok);
        // Switched off meanwhile: the login is kept, but nothing may use it.
        if (await blocked() != null) return null;
        return _hold(a, r);
      });
    } on PlatformException catch (e) {
      final error = e is FlutterAppAuthPlatformException ? e.platformErrorDetails.error : null;
      await note(a, _turnedDown.contains(error) ? AccountCheck.signIn : AccountCheck.unreachable);
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// What to say when [accessToken] gave none.
  Future<String> whyNoToken(ConnectedAccount a) async =>
      (await health())[a.secretName]?.check == AccountCheck.unreachable
          ? 'I could not reach ${a.label} for ${a.email} just now.'
          : '${a.email} needs signing in again. Use Sign in again in Connected accounts.';

  static const _turnedDown = {'invalid_grant', 'interaction_required', 'login_required', 'consent_required'};

  String? _hold(ConnectedAccount a, TokenResponse r) {
    final token = r.accessToken;
    if (token == null || token.isEmpty) return null;
    final until = (r.accessTokenExpirationDateTime ?? _now().add(const Duration(minutes: 30)))
        .subtract(const Duration(minutes: 1));
    _live[a.secretName] = (token: token, until: until, at: a.at);
    return token;
  }

  /// Signs Haley out of one account: forgets the token or password on the phone and, for Google,
  /// asks Google to cancel Haley's access too.
  Future<String> disconnect(ConnectedAccount a) async {
    await _invalidate(); // a read still on its way is dropped
    final p = _of(a.service);
    // The phone forgets it first, so nothing can use it while the service is being told. Taking it
    // off the list is what ends it, in both engines; erasing the sign-in follows.
    final String? secret;
    final bool saved, erased;
    try {
      final r = await _store(() async {
      // Signed in again since this was shown: that newer sign-in is not this one's to erase.
      if (!await _current(a)) return null;
      final secret = await _get(a.secretName);
      final saved = await _save([for (final b in await list()) if (b.secretName != a.secretName) b]);
      _live.remove(a.secretName);
      await _saveHealth({...await health()}..remove(a.secretName));
      return (secret, saved, await _erase(a.secretName));
      });
      if (r == null) return '${a.email} changed since you looked, so I left it as it is.';
      (secret, saved, erased) = r;
    } on TimeoutException {
      return _busy;
    }
    if (!saved && !erased) return 'The phone would not save that, so ${a.email} is still connected. Try again.';
    var revoked = false;
    if (p?.revoke != null && secret != null && secret.isNotEmpty &&
        !(a.service == AccountService.google && secret.startsWith(_legacyGoogle))) {
      try {
        // Browser credentials are real refresh tokens. Legacy markers are never sent.
        final token = secret;
        final client = web ?? http.Client();
        final r = await client.post(Uri.parse(p!.revoke!), body: {'token': ?token}).timeout(const Duration(seconds: 10));
        revoked = r.statusCode == 200;
      } on Object {
        // offline or refused: the phone has already forgotten it
      }
    }
    await _invalidate();
    if (!saved) return 'I erased the sign-in for ${a.email}, but the phone would not save the list, so it still shows. Disconnect it again.';
    final left = erased ? '' : ' Its sign-in could not be erased from the key store yet; I will try again.';
    return left.isEmpty ? _gone(a, revoked) : '${_gone(a, revoked)}$left';
  }

  static String _gone(ConnectedAccount a, bool revoked) => switch (a.service) {
      AccountService.google => revoked
          ? 'Disconnected ${a.email}, and Google cancelled Haley\'s access.'
          : 'Disconnected ${a.email} on this phone. Google still lists Haley until you remove it at myaccount.google.com, Security, Third-party connections.',
      AccountService.microsoft =>
        'Disconnected ${a.email} on this phone. To remove Haley from the account too, use account.microsoft.com, Privacy, Apps and services.',
      AccountService.mail => 'Disconnected ${a.email} and forgot its password.',
      };

  static Map<Object?, Object?>? _claims(String? idToken) {
    final parts = idToken?.split('.') ?? const [];
    if (parts.length < 2) return null;
    try {
      return jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1])))) as Map;
    } on Object {
      return null;
    }
  }

  /// The service's own lasting id for the account, or '' when it gave none. The token came
  /// straight from the service's own sign-in server, so its claims are that server's word.
  static String subjectFrom(String? idToken) {
    final c = _claims(idToken);
    return c?['sub'] == null ? '' : '${c!['iss'] ?? ''}|${c['tid'] ?? ''}|${c['sub']}';
  }

  /// The email address in a sign-in's ID token (its middle part), or null.
  static String? emailFrom(String? idToken) {
    final claims = _claims(idToken);
    final email = '${claims?['email'] ?? claims?['preferred_username'] ?? ''}'.trim();
    return email.contains('@') ? email : null;
  }
}
