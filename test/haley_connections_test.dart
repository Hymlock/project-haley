// Connected accounts: what is connected, what needs the owner, and the one button for it. The
// native side is a fake channel; the accounts, list, section and voice answers are the app's own.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/rendering.dart';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/screens/settings/haley_connections_section.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_chat_reply.dart';
import 'package:private_agent/services/haley_connections.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

String _id(String email) => 'x.${base64Url.encode(utf8.encode(jsonEncode({'email': email}))).replaceAll('=', '')}.y';

const _google = AccountProvider(
  service: AccountService.google, label: 'Google', clientId: 'test', authorize: 'https://example.test/a', token: 'https://example.test/t',
  back: ':/r', scopes: ['openid'], imapHost: 'i', smtpHost: 's', smtpPort: 465, smtpStartTls: false, leaves: 'test',
);

/// As HaleyChatReply.kt "choose": one app's choices, in the phone's own store.
Future<Map<String, Object>> _choose(Map a) async {
  final p = await SharedPreferences.getInstance();
  for (final (name, key) in const [('read', HaleyChatReply.keyRead), ('reply', HaleyChatReply.keyReply), ('astray', HaleyChatReply.keyAstray), ('tried', HaleyChatReply.keyTried), ('hands', HaleyChatReply.keyHands)]) {
    if (a[name] == null) continue;
    final had = {for (final x in (p.getString(key) ?? '').split(',')) if (x.isNotEmpty && x != a['package']) x};
    await p.setString(key, [...had, if (a[name] == true) a['package']].join(','));
  }
  return {'status': 'OK'};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('haley/chat');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<String, String> secrets;
  late HaleyAccounts accounts;
  late HaleyConnections connections;
  late DateTime now;
  var reader = true, signInAs = 'me@gmail.com';
  late Future<TokenResponse> Function() refresh;
  const locks = MethodChannel('haley/queue_locks');
  final held = <String, String>{};
  var tokens = 0, canPut = true;

  TokenResponse fresh([String? next]) => TokenResponse('token', next, DateTime(2030), null, 'Bearer', const [], null);
  PlatformException refused(String error) =>
      FlutterAppAuthPlatformException(code: 'token_failed', platformErrorDetails: FlutterAppAuthPlatformErrorDetails(error: error));

  /// The screen's or the card's own copy, over the same phone storage.
  HaleyAccounts engine() => HaleyAccounts(
    // Signed in for a token that is already old, so each use refreshes.
    authorize: (_) async => AuthorizationTokenResponse('t', 'r1', DateTime(2020), _id(signInAs), 'Bearer', const [], null, null),
    refresh: (_) => refresh(),
    getSecret: (n) async => secrets[n],
    putSecret: (n, v) async {
      if (!canPut) return false;
      secrets[n] = v;
      return true;
    },
    providers: const {AccountService.google: _google},
    now: () => now = now.add(const Duration(seconds: 1)),
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({HaleyAccounts.keyOn: true, HaleyAccounts.onlineKey: true, HaleyChatReply.keyOn: true,
      HaleyChatReply.keyRead: 'com.discord,com.facebook.orca', HaleyChatReply.keyReply: 'com.discord,com.facebook.orca'});
    secrets = {};
    reader = true;
    signInAs = 'me@gmail.com';
    now = DateTime(2026, 12, 11, 9);
    refresh = () async => fresh();
    canPut = true;
    held.clear();
    // As HaleyQueueLocks: one holder in the whole process, whichever engine asks.
    messenger.setMockMethodCallHandler(locks, (call) async {
      final name = call.arguments['name'] as String;
      if (call.method == 'acquire') return held.containsKey(name) ? null : held[name] = 'l${++tokens}';
      return held[name] == call.arguments['token'] && held.remove(name) != null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async => switch (call.method) {
          'status' => {'on': (await SharedPreferences.getInstance()).getBool(HaleyChatReply.keyOn) ?? false, 'reader': reader, 'count': 0},
          'apps' => [
              for (final (p, a, sure) in [('com.discord', 'Discord', true), ('com.facebook.orca', 'Messenger', true), ('com.reddit', 'Reddit', false)])
                {'package': p, 'app': a, 'sure': sure, 'sms': false},
            ],
          'choose' => await _choose(call.arguments as Map),
          _ => {'status': 'OK'},
        });
    accounts = engine();
    connections = HaleyConnections(accounts: accounts, chats: HaleyChatReply(), settings: () async => const []);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(locks, null);
  });

  Future<ConnectionState> state(String name) async => (await connections.load()).all.firstWhere((c) => c.name == name).state;

  test('only the service turning it down means sign in again; offline does not', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    expect(await state('Google'), ConnectionState.connected);
    refresh = () async => throw PlatformException(code: 'network');
    expect(await accounts.accessToken(a), isNull);
    expect(await state('Google'), ConnectionState.unreachable);
    refresh = () async => throw refused('invalid_grant');
    await accounts.accessToken(a);
    expect(await state('Google'), ConnectionState.needsSignIn);
    refresh = () async => throw PlatformException(code: 'network');
    await accounts.accessToken(a);
    expect(await state('Google'), ConnectionState.needsSignIn, reason: 'a later timeout does not hide it');
    refresh = () async => fresh();
    await accounts.accessToken(a);
    expect(await state('Google'), ConnectionState.connected);
  });

  test('a late refresh never brings back a disconnected account, and two uses share one refresh', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    var asked = 0;
    refresh = () async {
      asked++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return fresh('r2');
    };
    final both = [accounts.accessToken(a), accounts.accessToken(a)];
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await accounts.disconnect(a);
    expect(await Future.wait(both), [null, null]);
    expect(asked, 1);
    expect(secrets[a.secretName], isEmpty);
    expect(await accounts.list(), isEmpty);
    expect(await accounts.health(), isEmpty);
  });

  test('the screen and the card refresh one after the other, each with the newest sign-in', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single, card = engine();
    var at = 0, most = 0, n = 1;
    refresh = () async {
      at++;
      if (at > most) most = at;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      at--;
      return fresh('r${++n}');
    };
    expect(await Future.wait([accounts.accessToken(a), card.accessToken(a)]), ['token', 'token']);
    expect(most, 1);
    expect(secrets[a.secretName], 'r3');
  });

  test('a token already held stops at Off and at a disconnect by the other engine', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single, card = engine();
    expect(await card.accessToken(a), 'token');
    await accounts.setOn(false);
    expect(await card.accessToken(a), isNull);
    await accounts.setOn(true);
    expect(await card.accessToken(a), 'token');
    await accounts.disconnect(a);
    expect(await card.accessToken(a), isNull);
    await card.note(a, AccountCheck.ok);
    expect(await accounts.health(), isEmpty, reason: 'an old result is not written for a signed-out account');
  });

  test('off during a refresh keeps the new sign-in but hands out nothing', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    refresh = () async {
      await accounts.setOn(false);
      return fresh('r2');
    };
    expect(await accounts.accessToken(a), isNull);
    expect(secrets[a.secretName], 'r2');
  });

  test('off while the sign-in page is open: the late answer is not kept', () async {
    await accounts.setOn(false);
    expect(await accounts.connect(AccountService.google), contains('are off'));
    await accounts.setOn(true);
    final late = HaleyAccounts(
      authorize: (_) async {
        await accounts.setOn(false);
        return AuthorizationTokenResponse('t', 'r1', DateTime(2020), _id('me@gmail.com'), 'Bearer', const [], null, null);
      },
      getSecret: (n) async => secrets[n],
      putSecret: (n, v) async => (secrets[n] = v) == v,
      providers: const {AccountService.google: _google},
    );
    expect(await late.connect(AccountService.google), contains('Nothing was connected'));
    expect(secrets, isEmpty);
    expect(await accounts.list(), isEmpty);
  });

  test('signing in again as someone else keeps nothing until the owner adds them', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    refresh = () async => throw refused('invalid_grant');
    await accounts.accessToken(a);
    signInAs = 'other@gmail.com';
    expect(await accounts.connect(AccountService.google, again: a), contains('so nothing changed'));
    expect((await accounts.list()).map((x) => x.email), ['me@gmail.com']);
    expect(secrets.keys, [a.secretName]);
    expect(await accounts.connect(AccountService.google, again: a, addOther: (_) async => true), contains('me@gmail.com still needs signing in'));
    final all = (await connections.load()).all;
    expect({for (final c in all) if (c.account != null) c.detail: c.state},
        {'me@gmail.com': ConnectionState.needsSignIn, 'other@gmail.com': ConnectionState.connected});
  });

  test('the same address with another lasting id is a different account', () {
    ConnectedAccount of(String subject) => ConnectedAccount(service: AccountService.google, email: 'me@gmail.com', at: now, subject: subject);
    expect(of('iss||1').sameAs(of('iss||2')), isFalse);
    expect(of('iss||1').sameAs(of('')), isTrue, reason: 'signed in before ids were kept');
  });

  test('a rotated sign-in that can not be kept is said as needing sign-in, and not used', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    refresh = () async => fresh('r2');
    canPut = false;
    expect(await accounts.accessToken(a), isNull);
    expect(await state('Google'), ConnectionState.needsSignIn);
  });

  test('a sign-in the key store would not erase is unusable at once and erased later', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    canPut = false;
    expect(await accounts.disconnect(a), contains('could not be erased'));
    expect(secrets[a.secretName], isNotEmpty);
    expect(await accounts.accessToken(a), isNull);
    canPut = true;
    await connections.load();
    expect(secrets[a.secretName], isEmpty);
  });

  test('a missing or failing native lock stops changes on the phone and never sticks', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    HaleyAccounts.oneEngine = false;
    addTearDown(() => HaleyAccounts.oneEngine = true);
    final works = messenger.setMockMethodCallHandler;
    works(locks, null);
    expect(await accounts.disconnect(a), contains('nothing was changed'));
    expect(await accounts.connect(AccountService.google), contains('nothing was changed'));
    expect(await engine().accessToken(a), isNull);
    expect(await accounts.list(), hasLength(1));
    await connections.load(); // the section still opens
    works(locks, (call) async => call.method == 'acquire' ? 'l' : throw PlatformException(code: 'IO'));
    await accounts.note(a, AccountCheck.ok).timeout(const Duration(seconds: 2));
    expect(await accounts.disconnect(a).timeout(const Duration(seconds: 2)), contains('Disconnected'));
  });

  test('a list the phone would not save is never called disconnected or connected', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    final good = SharedPreferencesStorePlatform.instance;
    SharedPreferencesStorePlatform.instance = _ReadOnly(await good.getAll());
    addTearDown(() => SharedPreferencesStorePlatform.instance = good);
    expect(await accounts.disconnect(a), contains('still shows'));
    expect(await accounts.list(), hasLength(1));
    expect(secrets[a.secretName], isEmpty, reason: 'nothing left to use');
    expect(await engine().accessToken(a), isNull);
    signInAs = 'new@gmail.com';
    expect(await accounts.connect(AccountService.google), contains('nothing changed'));
    expect(secrets.values.where((v) => v.isNotEmpty), isEmpty);
  });

  test('signing in again keeps the old sign-in working until the new one is written down', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    final good = SharedPreferencesStorePlatform.instance;
    SharedPreferencesStorePlatform.instance = _ReadOnly(await good.getAll());
    addTearDown(() => SharedPreferencesStorePlatform.instance = good);
    final card = engine();
    expect(await accounts.connect(AccountService.google, again: a), contains('nothing changed'));
    expect((await accounts.list()).single.secretName, a.secretName);
    expect(await card.accessToken(a), 'token', reason: 'the old sign-in still works');
    SharedPreferencesStorePlatform.instance = good;
    await (await SharedPreferences.getInstance()).reload();
    expect(await accounts.connect(AccountService.google, again: a), startsWith('Connected'));
    final b = (await accounts.list()).single;
    expect(b.secretName, isNot(a.secretName));
    expect((secrets[a.secretName], secrets[b.secretName]), ('', 'r1'), reason: 'the old one is erased only now');
    expect(await accounts.usable(a), isFalse);
  });

  test('off or a disconnect while the sign-in is read from the key store: nothing is asked of the service', () async {
    await accounts.connect(AccountService.google);
    final a = (await accounts.list()).single;
    var asked = 0;
    Future<void> Function() during = () => accounts.setOn(false);
    HaleyAccounts slow() => HaleyAccounts(
          refresh: (_) async { asked++; return fresh(); },
          getSecret: (n) async { await during(); return 'r1'; },
          putSecret: (n, v) async => true,
          providers: const {AccountService.google: _google},
        );
    expect(await slow().accessToken(a), isNull);
    await accounts.setOn(true);
    during = () async => accounts.disconnect(a);
    expect(await slow().accessToken(a), isNull);
    expect(asked, 0);
  });

  test('an old handle can not disconnect a newer sign-in, and a use is checked again at the last moment', () async {
    await accounts.connect(AccountService.google);
    final old = (await accounts.list()).single;
    final newer = ConnectedAccount(service: old.service, email: old.email, at: old.at.add(const Duration(minutes: 1)), subject: old.subject);
    final p = await SharedPreferences.getInstance();
    await p.setString('haley_accounts_list', jsonEncode([newer.toJson()]));
    expect(await accounts.disconnect(old), contains('left it as it is'));
    expect(secrets[old.secretName], isNotEmpty);
    expect((await accounts.usable(old), await accounts.usable(newer)), (false, true));
    await accounts.setOn(false);
    expect(await accounts.usable(newer), isFalse);
  });

  test('a mail password is not read while accounts are off or after a disconnect', () async {
    final m = ConnectedAccount(service: AccountService.mail, email: 'me@home.org', at: now);
    final p = await SharedPreferences.getInstance();
    await p.setString('haley_accounts_list', jsonEncode([m.toJson()]));
    secrets[m.secretName] = 'pw';
    expect(await accounts.password(m), 'pw');
    await accounts.setOn(false);
    expect(await accounts.password(m), isNull);
    await accounts.setOn(true);
    await engine().disconnect(m);
    secrets[m.secretName] = 'pw';
    expect(await accounts.password(m), isNull);
  });

  test('chat apps: off until chosen, needs permission, ready', () async {
    expect(await state('Discord'), ConnectionState.ready);
    expect(await state('Reddit'), ConnectionState.off, reason: 'never chosen');
    reader = false;
    expect(await state('Discord'), ConnectionState.needsPermission);
    reader = true;
    await connections.chats.setApp('com.discord', read: false);
    final d = (await connections.chats.apps()).first;
    expect((d.read, d.reply), (false, true), reason: 'reading and replying are separate choices');
    await connections.chats.setOn(false);
    expect(await state('Messenger'), ConnectionState.off);
  });

  test('the old single switch carries over; turning it on now chooses no app', () async {
    SharedPreferences.setMockInitialValues({HaleyChatReply.keyOn: true});
    expect([for (final a in await HaleyChatReply().apps()) if (a.read && !a.reply) a.label], ['Discord', 'Messenger']);
    SharedPreferences.setMockInitialValues({});
    await HaleyChatReply().setOn(true);
    expect([for (final a in await HaleyChatReply().apps()) if (a.read || a.reply) a.label], isEmpty);
  });

  test('voice: what is connected, one app, and what to turn on', () async {
    final route = HaleyAccountRoute(accounts: accounts, connections: connections);
    await connections.chats.apps();
    expect(route.wants('is Discord connected?'), isTrue);
    expect(route.wants('connect to Messenger'), isTrue);
    expect(route.wants('connect my headphones'), isFalse);
    expect((await route.answer('is Discord connected?'))!.spoken, contains('Discord is ready'));
    expect((await route.answer('which accounts are connected?'))!.spoken, contains('Connected: Discord and Messenger'));
    await connections.chats.setOn(false);
    await connections.chats.setApp('com.facebook.orca', read: false, reply: false);
    expect((await route.answer('connect to Messenger'))!.spoken, contains('Turn on Messenger?'));
    expect((await route.answer('no'))!.spoken, contains('stays off'));
    expect(await state('Messenger'), ConnectionState.off);
    await route.answer('connect to Messenger');
    expect((await route.answer('yes'))!.spoken, contains('Messenger is ready'));
    expect(await state('Messenger'), ConnectionState.ready);
  });

  testWidgets('the section leads with what needs the owner and acts on it', (tester) async {
    tester.view.physicalSize = const Size(1080, 5600);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    reader = false;
    var allowed = 0, controlAsked = 0;
    await tester.runAsync(() async {
      await SettingsService.instance.keysLoaded;
      await accounts.connect(AccountService.google);
      final shot = Platform.environment['HALEY_SHOT'];
      if (shot == null) return;
      for (final (family, file) in [('Roboto', 'roboto-regular.ttf'), ('MaterialIcons', 'materialicons-regular.otf')]) {
        final bytes = File('${Platform.environment['HALEY_FONTS']}/$file').readAsBytesSync();
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(bytes)))).load();
      }
    });
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.dark(),
      home: RepaintBoundary(key: key, child: Scaffold(body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: HaleyConnectionsSection(connections: connections, allowReader: () async {
          allowed++;
          reader = true;
        }, allowControl: () async => controlAsked++),
      ))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('1 connected, 1 needs you'), findsOneWidget);
    expect(find.text('Let online models work on my Google content'), findsOneWidget); // under the Google account
    expect(tester.getTopLeft(find.text('Needs you')).dy, lessThan(tester.getTopLeft(find.text('Online accounts')).dy));
    await tester.ensureVisible(find.textContaining('More apps'));
    await tester.pump();
    await tester.tap(find.textContaining('More apps'));
    await tester.pump();
    expect(find.text('Turn on'), findsOneWidget); // Reddit, found but never chosen
    await tester.ensureVisible(find.text('Discord'));
    await tester.tap(find.text('Discord'));
    await tester.pumpAndSettle();
    // Sending new messages by screen is its own choice, off until made, and asks for screen control.
    expect(find.text('Allow screen control'), findsNothing);
    await tester.tap(find.text('Send new messages by screen'));
    await tester.pumpAndSettle();
    expect([for (final a in await HaleyChatReply().apps()) if (a.hands) a.label], ['Discord']);
    await tester.tap(find.text('Allow screen control'));
    await tester.pumpAndSettle();
    expect(controlAsked, 1);
    if (Platform.environment['HALEY_SHOT'] case final path?) {
      await tester.runAsync(() async {
        final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
        File(path).writeAsBytesSync((await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List());
      });
    }
    await tester.ensureVisible(find.text('Allow'));
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    expect(allowed, 1);
    expect(find.text('Needs you'), findsNothing);
    expect(find.text('Ready'), findsNWidgets(2));
    expect(find.text('Let online models work on my Google content'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3)); // the switch's wait for the saved keys
  });
}

/// Storage that reads but keeps nothing new.
class _ReadOnly extends SharedPreferencesStorePlatform {
  _ReadOnly(this._all);
  final Map<String, Object> _all;
  @override
  Future<Map<String, Object>> getAll() async => {..._all};
  @override
  Future<bool> setValue(String type, String key, Object value) async => false;
  @override
  Future<bool> remove(String key) async => false;
  @override
  Future<bool> clear() async => false;
}
