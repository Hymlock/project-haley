import 'dart:async';
import 'dart:io';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_google_media.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_mail.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/haley_conversation_log.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Inbox extends HaleyMail {
  _Inbox(HaleyAccounts superAccounts) : super(accounts: superAccounts);
  @override
  Future<MailFetch> fetch({
    List<ConnectedAccount>? accounts,
    int limit = 5,
    String? search,
    String? from,
    int chars = 600,
  }) async => (
    items: [
      (
        account: 'test@example.test',
        from: 'QA_SENDER',
        subject: 'QA_SUBJECT',
        snippet: 'QA_BODY',
        at: null,
        seen: false,
        address: 'sender@example.test',
      ),
    ],
    error: null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const marker = 'QA_PRIVATE_571';
  late HaleyAccounts accounts;
  late HaleyAccountRoute route;
  late DateTime now;
  late Directory library;
  late Map<String, String> secrets;
  late String email;
  late int revokeStatus;
  late List<String> paths;
  late List<String> prompts;
  Completer<void>? hold;
  Completer<void>? started;
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'haley_accounts': true,
      'haley_online_allowed': true,
      'ai_provider': 'openai',
      'ordinary-memory': 'keep',
      'haley_open_turn_v1': jsonEncode({
        'request': 'search Drive',
        'reply': marker,
      }),
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await SettingsService.instance.init();
    await SettingsService.instance.refresh();
    now = DateTime.now();
    email = 'test@example.test';
    revokeStatus = 200;
    secrets = {};
    paths = [];
    prompts = [];
    library = await Directory.systemTemp.createTemp('haley-private-test-');
    final ai = AiService.instance;
    final oldOrder = ai.routeModelForTest;
    ai.routeModelForTest = () async => 'online';
    ai.onlineForTest = (messages) async {
      prompts.add(jsonEncode(messages));
      return 'NEW';
    };
    accounts = HaleyAccounts(
      providers: {
        AccountService.google: const AccountProvider(
          service: AccountService.google,
          label: 'Google',
          clientId: 'qa-client',
          authorize: 'https://example.test/auth',
          token: 'https://example.test/token',
          back: ':/r',
          scopes: ['openid', 'email'],
          imapHost: '',
          smtpHost: '',
          smtpPort: 0,
          smtpStartTls: false,
          leaves: '',
          revoke: 'https://example.test/revoke',
        ),
      },
      authorize: (_) async => AuthorizationTokenResponse(
        'qa-access',
        'qa-refresh',
        now.add(const Duration(hours: 1)),
        'x.' +
            base64Url
                .encode(utf8.encode(jsonEncode({'email': email})))
                .replaceAll('=', '') +
            '.y',
        'Bearer',
        null,
        null,
        null,
      ),
      getSecret: (key) async => secrets[key],
      putSecret: (key, value) async {
        if (value.isEmpty) {
          secrets.remove(key);
        } else {
          secrets[key] = value;
        }
        return true;
      },
      web: MockClient((req) async {
        paths.add(req.url.path);
        return http.Response('', revokeStatus);
      }),
    );
    await accounts.connect(AccountService.google);
    final media = HaleyGoogleMedia(
      accounts: accounts,
      library: () async => library,
      web: () => MockClient((r) async {
        final path = r.url.path;
        paths.add(path);
        if (hold != null) {
          started!.complete();
          await hold!.future;
        }
        if (path.contains('youtube'))
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 'qa123',
                  'snippet': {
                    'title': marker,
                    'resourceId': {'channelId': 'qa123'},
                  },
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        if (path.endsWith('/qa123'))
          return http.Response(
            'QA_DOWNLOAD',
            200,
            headers: {'content-type': 'text/plain'},
          );
        if (r.method == 'POST')
          return http.Response(
            '{"id":"uploaded"}',
            200,
            headers: {'content-type': 'application/json'},
          );
        return http.Response(
          jsonEncode({
            'files': [
              {'id': 'qa123', 'name': marker, 'mimeType': 'text/plain'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    route = HaleyAccountRoute(
      accounts: accounts,
      mail: _Inbox(accounts),
      google: media,
      findFile: (_) async => File(library.path + '/' + marker),
      now: () => now,
    );
    final oldRoute = HaleyAccountRoute.instance;
    HaleyAccountRoute.instance = route;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() async {
      hold = null;
      started = null;
      HaleyAccountRoute.instance = oldRoute;
      route.clearContext();
      HaleyHeadlessTurn.cardUnlocked = false;
      ai.onlineForTest = null;
      ai.routeModelForTest = oldOrder;
      debugDefaultTargetPlatformOverride = null;
      await library.delete(recursive: true);
    });
  });

  Future<void> follow() async {
    await HaleyOpenTurn.resolve(
      'Actually, the newer one',
      by: HaleyOpenTurn.card,
      ask: (m) => AiService.instance.plainRoute(
        system: 'Resolve',
        message: m,
        phone: () async => false,
      ),
    );
  }

  test(
    'card delivers account data locally and ordinary follow-ups still use the chosen provider',
    () async {
      final card = HaleyHeadlessTurn();
      for (final (ask, expected) in [
        ('check my email', 'QA_SUBJECT'),
        ('read my latest email', 'QA_BODY'),
        ('search my drive for budgets', marker),
        ('download budgets from my drive', marker),
        ('my youtube playlists', marker),
        ('my youtube subscriptions', marker),
      ]) {
        final out = await card.dispatchFromHome(ask);
        expect(out['privateRead'], true, reason: ask);
        expect(out['spoken'], contains(expected));
        expect(HaleyHeadlessTurn.lastSpoken, isEmpty);
        await follow();
        expect(prompts, isEmpty);
      }
      expect(
        await File(library.path + '/' + marker).readAsString(),
        'QA_DOWNLOAD',
      );
      expect(
        (await card.run('give me the details'))['spoken'],
        contains(marker),
      );
      expect(
        (await card.run('upload test to my drive'))['spoken'],
        contains('Upload'),
      );
      expect(paths.where((p) => p.contains('/upload')), isEmpty);
      final marks = HaleyUndo.instance.marks;
      expect((await card.run('yes'))['spoken'], contains('Uploaded'));
      expect(paths.where((p) => p.contains('/upload')), hasLength(1));
      expect(HaleyUndo.instance.marks, marks + 1, reason: '"undo" must not reach past the upload to something older');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('haley_open_turn_v1'), isFalse);
      expect(prefs.getString('ordinary-memory'), 'keep');
      await HaleyOpenTurn.write(
        request: 'Find a recipe',
        reply: 'ORDINARY',
        by: HaleyOpenTurn.card,
      );
      await follow();
      expect(prompts.single, contains('ORDINARY'));
      expect(prompts.single, isNot(contains(marker)));
      await prefs.setBool('haley_online_allowed', false);
      await SettingsService.instance.refresh();
      await follow();
      expect(prompts, hasLength(1));
    },
  );

  test(
    'screen displays privately without supplying generic reply history',
    () async {
      final screen = JarvisService.instance;
      await screen.processCommand(
        'my youtube playlists',
        origin: JarvisTurnOrigin.ownerTyped,
      );
      expect(route.display.value, contains(marker));
      expect(screen.lastJarvisSpeech, isEmpty);
      expect(screen.lastUserSpeech, isEmpty);
      await HaleyConversationLog.instance.note(
        screen.lastUserSpeech,
        screen.lastJarvisSpeech,
      );
      expect(await HaleyOpenTurn.read(), isNull);
      await follow();
      expect(prompts, isEmpty);
    },
  );

  for (final status in [200, 503]) {
    test(
      'revoke $status clears context and invalidates unfinished reads',
      () async {
        await route.answer('read my latest email');
        final copy = File(library.path + '/owner-copy');
        await copy.writeAsString(marker);
        revokeStatus = status;
        started = Completer();
        hold = Completer();
        final pending = route.answer('my youtube playlists');
        await started!.future;
        await accounts.disconnect((await accounts.list()).single);
        expect(route.display.value, isNull);
        expect(route.wants('repeat that'), isFalse);
        expect(paths, contains('/revoke'));
        expect(secrets, isEmpty);
        hold!.complete();
        final out = await pending;
        expect(out!.spoken, isNot(contains(marker)));
        expect(out.result?['privateRead'], true);
        expect(await copy.readAsString(), marker);
        await follow();
        expect(prompts, isEmpty);
      },
    );
  }

  test(
    'account switch, expiry and restart discard private continuations',
    () async {
      await route.answer('my youtube playlists');
      email = 'next@example.test';
      await accounts.connect(AccountService.google);
      expect(route.wants('repeat that'), isFalse);
      await route.answer('my youtube playlists');
      now = now.add(const Duration(minutes: 3));
      expect(route.wants('repeat that'), isFalse);
      expect(route.display.value, isNull);
      final fresh = HaleyAccountRoute(accounts: accounts);
      expect(fresh.wants('repeat that'), isFalse);
      expect(await HaleyOpenTurn.read(), isNull);
    },
  );
}
