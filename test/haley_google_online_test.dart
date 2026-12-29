import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/screens/settings/haley_account_notice.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_account_ask.dart';
import 'package:private_agent/services/haley_account_model.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_continuation.dart';
import 'package:private_agent/services/haley_google_media.dart';
import 'package:private_agent/services/haley_headless_turn.dart';
import 'package:private_agent/services/haley_mail.dart';
import 'package:private_agent/services/haley_run.dart';
import 'package:private_agent/services/jarvis_service.dart';
import 'package:private_agent/services/jarvis_memory_gate.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const first = 'SYNTH_FIRST_111', second = 'SYNTH_SECOND_222', file = 'SYNTH_FILE_333', tube = 'SYNTH_TUBE_444';

class _Mail extends HaleyMail {
  _Mail(HaleyAccounts a) : super(accounts: a);
  final sent = <String>[];
  Completer<void>? hold;
  @override
  Future<MailFetch> fetch({List<ConnectedAccount>? accounts, int limit = 5, String? search, String? from, int chars = 600}) async {
    await hold?.future;
    return (
      items: <MailItem>[
        if (from != 'bo') (account: 'me@example.test', from: 'Ann', subject: 'Rent', snippet: first, at: null, seen: false, address: 'ann@example.test'),
        if (from != 'ann') (account: 'me@example.test', from: 'Bo', subject: 'Trip', snippet: second, at: null, seen: true, address: 'bo@example.test'),
      ].take(limit).toList(),
      error: null,
    );
  }

  @override
  Future<String?> send(ConnectedAccount a, {required String to, required String subject, required String body}) async {
    sent.add('$to|$subject|$body');
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late final ai = AiService.instance;
  final settings = SettingsService.instance;
  late final model = HaleyAccountModel();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late HaleyAccounts accounts;
  late _Mail mail;
  late HaleyAccountRoute route;
  late List<String> online; // what the fake provider received
  late List<String> phone; // what the on-phone model received
  Future<String> Function()? reply;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'haley_accounts': true,
      'haley_online_allowed': true,
      'ai_provider': 'openai',
      'haley_accounts_list': jsonEncode([
        ConnectedAccount(service: AccountService.google, email: 'me@example.test', at: DateTime(2026)).toJson(),
      ]),
    });
    await settings.init();
    await settings.reloadFlags();
    for (final p in SettingsService.providers.keys) {
      await settings.setProviderKey(p, 'k');
    }
    HaleyRuns.instance.resetForTest();
    online = [];
    phone = [];
    reply = null;
    final order = ai.chatModelForTest;
    ai.chatModelForTest = () async => 'online';
    ai.accountOnlineForTest = (provider, baseUrl, body, messages) async {
      online.add(jsonEncode({'to': baseUrl, 'body': body, 'messages': messages}));
      return await reply?.call() ?? 'ONLINE ANSWER';
    };
    messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/embedded_chat'), (call) async {
      phone.add(jsonEncode(call.arguments));
      return 'PHONE ANSWER';
    });
    accounts = HaleyAccounts(
      providers: const {
        AccountService.google: AccountProvider(
            service: AccountService.google, label: 'Google', clientId: 'qa', authorize: 'https://example.test/a',
            token: 'https://example.test/t', back: ':/oauth2redirect', scopes: [], imapHost: '', smtpHost: '', smtpPort: 0,
            smtpStartTls: false, leaves: '', revoke: 'https://example.test/revoke'),
      },
      getSecret: (_) async => 'refresh',
      putSecret: (_, _) async => true,
      refresh: (_) async => throw PlatformException(code: 'unused'),
      web: MockClient((_) async => http.Response('', 200)),
    );
    mail = _Mail(accounts);
    route = HaleyAccountRoute(accounts: accounts, mail: mail, google: _Media(accounts), model: model);
    final old = HaleyAccountRoute.instance;
    HaleyAccountRoute.instance = route;
    HaleyHeadlessTurn.cardUnlocked = true;
    addTearDown(() {
      HaleyAccountRoute.instance = old;
      HaleyAccountRoute.showNotice = null;
      HaleyHeadlessTurn.cardUnlocked = false;
      route.clearContext();
      ai.chatModelForTest = order;
      ai.accountOnlineForTest = null;
      messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/embedded_chat'), null);
    });
  });

  Future<void> agree() async => expect(await model.agree(await model.state(), confirmed: true), isTrue);

  Future<void> nothingKept() async {
    final prefs = await SharedPreferences.getInstance();
    final all = [for (final k in prefs.getKeys()) '$k=${prefs.get(k)}'].join('\n');
    expect(all, isNot(contains('SYNTH_')));
    expect(all, isNot(contains('ONLINE ANSWER')));
    expect(all, isNot(contains('PHONE ANSWER')));
    expect(await HaleyOpenTurn.read(), isNull);
    expect(JarvisService.instance.lastJarvisSpeech, isNot(contains('SYNTH_')));
  }

  test('switch off: the online provider gets nothing, the phone answers, nothing is kept', () async {
    final logs = <String>[];
    final old = debugPrint;
    debugPrint = (m, {wrapWidth}) => logs.add('$m');
    addTearDown(() => debugPrint = old);
    for (final ask in [
      'summarize my unread emails',
      'what did the last email from ann say about the rent',
      'summarize the budget in my drive',
      'which of my youtube subscriptions are about cooking',
    ]) {
      final out = await route.answer(ask);
      expect(out!.spoken, 'PHONE ANSWER', reason: ask);
      expect(out.result?['privateRead'], isTrue);
    }
    expect(online, isEmpty);
    expect(phone, hasLength(4));
    await nothingKept();
    await agree();
    await route.answer('summarize my unread emails');
    await nothingKept();
    expect(logs.join(), isNot(contains('SYNTH_')));
  });

  test('switch on: the provider gets only what this request is about', () async {
    await agree();
    await route.answer('what did the last email from ann say');
    expect(online.single, allOf(contains(first), isNot(contains(second))));
    await route.answer('what did the last email from bo say');
    expect(online.last, allOf(contains(second), isNot(contains(first)), isNot(contains('ONLINE ANSWER'))));
    await route.answer('summarize the budget in my drive');
    expect(online.last, allOf(contains(file), isNot(contains('SYNTH_FIRST')), isNot(contains('SYNTH_SECOND'))));
    await route.answer('which of my youtube playlists are about cooking');
    expect(online.last, allOf(contains(tube), isNot(contains(file))));
    expect(phone, isEmpty);
    // Reading out needs no model at all.
    await route.answer('read my last email');
    await route.answer('search my drive for budget');
    expect(online, hasLength(4));
    // The phone's own model when asked for by name.
    expect((await route.answer('summarize my last email offline'))!.spoken, 'PHONE ANSWER');
    expect(online, hasLength(4));
  });

  test('a provider whose terms allow training gets nothing and the owner is told why', () async {
    for (final p in ['deepseek', 'nvidia']) {
      await settings.setProvider(p);
      expect(await model.agree(await model.state(), confirmed: true), isFalse);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(HaleyAccountModel.keyOn, true);
      final out = await route.answer('summarize my last email');
      expect(out!.spoken, allOf(contains('PHONE ANSWER'), contains('did not send it')), reason: p);
    }
    expect(online, isEmpty);
  });

  test('a changed provider or address stops until the owner agrees again', () async {
    await agree();
    await settings.setProvider('xai');
    await settings.setModel('m');
    var out = await route.answer('summarize my last email');
    expect(out!.spoken, contains('you have not agreed to xAI (Grok) as it is now'));
    await settings.setProvider('openai'); // going back does not bring the agreement back
    await route.answer('summarize my last email');
    expect(online, isEmpty);
    await agree();
    await route.answer('summarize my last email');
    expect(online, hasLength(1));
    await settings.setBaseUrl('https://elsewhere.example.test/v1');
    out = await route.answer('summarize my last email');
    expect(out!.spoken, contains('elsewhere.example.test'));
    expect(online, hasLength(1));
  });

  test('another key for the same provider is agreed to anew, and the same key is not', () async {
    await settings.setProvider('gemini');
    await agree();
    await settings.setProviderKey('gemini', 'k');
    expect((await model.state()).why, isNull, reason: 'the same key again');
    await settings.setProviderKey('openai', 'other');
    expect((await model.state()).why, isNull, reason: 'a key for another provider');

    await settings.setProviderKey('gemini', 'SYNTH_FREE_KEY');
    expect((await model.state()).paused, isTrue);
    await route.answer('summarize my unread emails');
    expect(online, isEmpty);

    final shown = await model.state();
    await settings.setProviderKey('gemini', 'SYNTH_THIRD_KEY');
    expect(await model.agree(shown, confirmed: true), isFalse, reason: 'the notice was about the key before');
    await agree();
    expect((await model.state()).why, isNull);

    await settings.setProviderKey('gemini', '');
    await settings.setProviderKey('gemini', 'SYNTH_THIRD_KEY');
    expect((await model.state()).paused, isTrue, reason: 'removed in between');
    await nothingKept();
  });

  test('a key changed by the other engine is read again before it is judged', () async {
    final sealed = <String, String>{};
    const secrets = MethodChannel('haley/secrets');
    messenger.setMockMethodCallHandler(secrets, (call) async {
      final name = call.arguments['name'] as String;
      if (call.method == 'get') return sealed[name];
      sealed[name] = call.arguments['value'] as String;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secrets, null));
    await settings.setProvider('gemini');
    await settings.setProviderKey('gemini', 'PAID');
    await agree();
    // As the other engine leaves it: the new key sealed, its turn raised, this memory untouched.
    sealed['model_key_gemini'] = 'FREE';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('ai_key_turn_gemini', settings.keyTurn('gemini') + 2);
    final s = await model.state();
    expect((s.paused, s.target.key), (true, 'FREE'));
  });

  test('consent for an old key cannot cover a new key while replacement is settling', () async {
    final sealed = <String, String>{};
    final putEntered = Completer<void>();
    final commitKey = Completer<void>();
    final keyVisible = Completer<void>();
    final finishPut = Completer<void>();
    const secrets = MethodChannel('haley/secrets');
    messenger.setMockMethodCallHandler(secrets, (call) async {
      final name = call.arguments['name'] as String;
      if (call.method == 'get') return sealed[name];
      final value = call.arguments['value'] as String;
      if (value == 'FREE-TEST') {
        putEntered.complete();
        await commitKey.future;
        sealed[name] = value;
        keyVisible.complete();
        await finishPut.future;
      } else {
        sealed[name] = value;
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secrets, null));
    await settings.setProvider('gemini');
    await settings.setProviderKey('gemini', 'PAID-TEST');
    final replacing = settings.setProviderKey('gemini', 'FREE-TEST');
    try {
      await putEntered.future.timeout(const Duration(seconds: 5));
      final shown = await model.state();
      expect(shown.target.key, 'PAID-TEST');
      final agreed = await model.agree(shown, confirmed: true);
      commitKey.complete();
      await keyVisible.future.timeout(const Duration(seconds: 5));
      // Simulate a reader starting up while native storage exposes the replacement,
      // but before the write callback has allowed the second generation bump.
      await settings.refresh();
      final state = await model.state();
      expect(state.target.key, 'FREE-TEST');
      expect(!agreed || state.why != null, isTrue,
          reason: 'Consent shown for the previous key must not authorize the newly visible key');
      await route.answer('summarize my unread emails');
      expect(online, isEmpty);
    } finally {
      if (!commitKey.isCompleted) commitKey.complete();
      finishPut.complete();
      await replacing;
    }
  });

  test('overlapping key saves for one provider end with the last one, and nothing is agreed meanwhile', () async {
    final sealed = <String, String>{}, order = <String>[];
    final entered = Completer<void>(), release = Completer<void>();
    const secrets = MethodChannel('haley/secrets');
    messenger.setMockMethodCallHandler(secrets, (call) async {
      final name = call.arguments['name'] as String;
      if (call.method == 'get') return sealed[name];
      final value = call.arguments['value'] as String;
      if (value == 'FREE-QA') {
        entered.complete();
        await release.future;
      }
      order.add(value);
      sealed[name] = value;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secrets, null));
    await settings.setProvider('gemini');
    // As the first-run page does on every letter: neither is waited for.
    final first = settings.setProviderKey('gemini', 'FREE-QA');
    await entered.future.timeout(const Duration(seconds: 5));
    final second = settings.setProviderKey('gemini', 'PAID-QA');
    await settings.setProviderKey('openai', 'OTHER'); // another provider does not wait for it
    expect(await model.agree(await model.state(), confirmed: true), isFalse);
    release.complete();
    await Future.wait([first, second]);
    expect(order, ['OTHER', 'FREE-QA', 'PAID-QA']);
    expect(await model.agree(await model.state(), confirmed: true), isTrue);
    await settings.refresh();
    final s = await model.state();
    expect((s.target.key, s.why), ('PAID-QA', null));
  });

  test('the plain key of an older build is sealed in its turn, and a key typed meanwhile wins', () async {
    final sealed = <String, String>{};
    Completer<void>? hold;
    var canSeal = true;
    const secrets = MethodChannel('haley/secrets');
    messenger.setMockMethodCallHandler(secrets, (call) async {
      final name = call.arguments['name'] as String;
      if (call.method == 'get') return sealed[name];
      await hold?.future;
      if (!canSeal) return false;
      sealed[name] = call.arguments['value'] as String;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secrets, null));
    final prefs = await SharedPreferences.getInstance();

    // The upgrade: in use and sealed, the plain one gone; kept while the key store refuses it.
    await prefs.setString('ai_api_key', 'OLD');
    await settings.reloadFlags();
    canSeal = false;
    await settings.loadProviderKeys();
    await prefs.reload();
    expect((settings.apiKey, prefs.getString('ai_api_key')), ('OLD', 'OLD'));
    canSeal = true;
    await settings.loadProviderKeys();
    await prefs.reload();
    expect((settings.apiKey, sealed['model_key_openai'], prefs.getString('ai_api_key')), ('OLD', 'OLD', null));

    // Typed while it is being moved, and typed just before.
    for (final before in [false, true]) {
      await prefs.setString('ai_api_key', 'OLDER');
      await settings.reloadFlags();
      hold = Completer<void>();
      final moving = <Future<void>>[];
      if (!before) moving.add(settings.loadProviderKeys());
      moving.add(settings.setProviderKey('openai', 'TYPED $before'));
      if (before) moving.add(settings.loadProviderKeys());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      hold.complete();
      await Future.wait(moving);
      await settings.refresh();
      await prefs.reload();
      expect((settings.apiKey, sealed['model_key_openai'], prefs.getString('ai_api_key')), ('TYPED $before', 'TYPED $before', null));
      expect(settings.keyTurn('openai').isEven, isTrue);
    }
  });

  test('a key change cut off by a crash is settled at the next start, and asked about again', () async {
    await settings.setProvider('gemini');
    await agree();
    final prefs = await SharedPreferences.getInstance();
    final turn = settings.keyTurn('gemini');
    expect(turn.isEven, isTrue);
    await prefs.setInt('ai_key_turn_gemini', turn + 1);
    final shown = await model.state();
    expect(shown.refused, isNotNull);
    expect(await model.agree(shown, confirmed: true), isFalse);
    await settings.settleKeys();
    await settings.setProviderKey('gemini', 'k'); // the key store has no memory here
    final s = await model.state();
    expect((s.refused, s.paused), (null, true));
    await agree();
    expect((await model.state()).why, isNull);
  });

  test('nothing goes online when the request ends while the settings are read', () async {
    await agree();
    for (final where in [AskWhere.online, AskWhere.either]) {
      ai.chatModelForTest = () async => where == AskWhere.online ? 'online' : 'phone';
      // [either]: the phone's model gives nothing, so the online one would be next.
      messenger.setMockMethodCallHandler(const MethodChannel('com.local.haley/embedded_chat'), (_) async => '');
      var asked = 0;
      final got = await model.answer(system: 's', ask: 'a', content: first, where: where, current: () async => ++asked == 1);
      expect((got.text, asked, online.length), (null, 2, 0), reason: '$where');
    }
  });

  test('a custom address needs the owner to state its terms; free Gemini likewise', () async {
    await settings.setProvider('custom');
    await settings.setModel('m');
    await settings.setBaseUrl('https://models.example.test/v1');
    final s = await model.state();
    expect(s.confirm, contains('models.example.test'));
    expect(await model.agree(s, confirmed: false), isFalse);
    expect((await route.answer('summarize my last email using the online model'))!.spoken, contains('Want me to let models.example.test'));
    expect(online, isEmpty);
    expect(await model.agree(s, confirmed: true), isTrue);
    await route.answer('summarize my last email');
    expect(online.single, contains('models.example.test'));
    await settings.setBaseUrl('http://models.example.test/v1');
    expect((await model.state()).refused, contains('secure'));
    await settings.setProvider('gemini');
    expect((await model.state()).confirm, contains('paid'));
    expect(await model.agree(await model.state(), confirmed: false), isFalse);
  });

  test('OpenRouter is told to use only hosts that keep nothing', () async {
    await settings.setProvider('openrouter');
    await agree();
    await route.answer('summarize my last email');
    expect(online.single, contains('"data_collection":"deny"'));
  });

  test('a reply that comes after a disconnect or lock is dropped, and nothing is sent after one', () async {
    await agree();
    final held = Completer<String>();
    reply = () => held.future;
    final late = route.answer('summarize my last email');
    while (online.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await accounts.disconnect((await accounts.list()).single);
    held.complete(first);
    expect((await late)!.spoken, isNot(contains(first)));
    expect(route.display.value, isNull);
    expect(route.wants('repeat that'), isFalse);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('haley_accounts_list', jsonEncode([ConnectedAccount(service: AccountService.google, email: 'me@example.test', at: DateTime(2026)).toJson()]));
    mail.hold = Completer<void>();
    final locked = route.answer('summarize my last email');
    await Future<void>.delayed(Duration.zero);
    route.clearContext(); // what the lock does
    mail.hold!.complete();
    expect((await locked)!.spoken, contains('ended'));
    expect(online, hasLength(1));
    expect(phone, isEmpty);
  });

  test('a drafted reply is sent only after a yes, to the address read back', () async {
    reply = () async => 'I will be there.';
    await agree();
    final out = await route.answer('draft a reply to my last email from ann');
    expect(out!.spoken, allOf(contains('ann@example.test'), endsWith('Send it?')));
    expect(mail.sent, isEmpty);
    await route.answer('yes');
    expect(mail.sent.single, 'ann@example.test|Re: Rent|I will be there.');
    await route.answer('read my last email');
    await route.answer('reply to that saying see you Friday');
    expect(online, hasLength(1)); // the owner's own words need no model
    await route.answer('yes');
    expect(mail.sent.last, endsWith('See you Friday'));
  });

  test('by voice: allowed only through the notice, kept on the phone at once', () async {
    expect((await route.answer('let online models use my google content', withoutScreen: true))!.result?['launch'], 'haley-app');
    expect((await model.state()).on, isFalse);
    HaleyAccountRoute.showNotice = () async => false;
    await route.answer('let online models use my google content');
    expect((await model.state()).on, isFalse);
    HaleyAccountRoute.showNotice = () async => model.agree(await model.state(), confirmed: true);
    // Off and asked for by name: she offers, and one yes with the notice carries on.
    expect((await route.answer('summarize my last email with the online model'))!.spoken, contains('Want me to let OpenAI'));
    expect(online, isEmpty);
    expect((await route.answer('yes'))!.spoken, 'ONLINE ANSWER');
    await route.answer('keep my google content on the phone');
    expect((await model.state()).on, isFalse);
    await route.answer('summarize my last email');
    expect(online, hasLength(1));
  });

  test('an account request mixed with another works on the card and leaves no content in the queue', () async {
    final events = <Object?>[];
    final turn = HaleyHeadlessTurn(now: () => '3:12 PM', documentReply: (_) async => null, documentGoal: (_) async => null, announce: events.add);
    final out = await turn.dispatchFromHome('read my last email and then what time is it');
    expect(out['spoken'], allOf(contains(first), contains('3:12')));
    expect(out['privateRead'], isTrue);
    expect(HaleyHeadlessTurn.lastSpoken, isNot(contains(first)));
    expect('$events${HaleyRuns.instance.runs.map((r) => r.toJson())}', isNot(contains(first)));
    expect(route.whole('reply to my last email saying I am late and call me'), isTrue);
  });

  test('an account request mixed with another works on the screen', () async {
    await JarvisService.instance.processCommand('read my last email and then what time is it', origin: JarvisTurnOrigin.ownerTyped);
    expect(route.display.value, contains(first));
    expect(JarvisService.instance.lastJarvisSpeech, allOf(contains('It is'), isNot(contains(first))));
  });

  test('ordinary words are not taken for account requests', () {
    for (final s in [
      'what is my email address', 'how do i set up email', 'what is the best email app', 'write me a story', 'summarize this page',
      'draft a reply', 'reply to my last text saying hi', 'explain gravity', 'what does that mean', 'what is the capital of france',
    ]) {
      expect(AccountAsk.read(s), isNull, reason: s);
    }
    final a = AccountAsk.read("summarize today's emails from sam")!;
    expect((a.from, a.days, a.count), ('sam', 0, 8));
    expect(AccountAsk.read('is there anything important in my inbox')!.source, AskSource.mail);
    expect(AccountAsk.read("what did sam's last email say")!.from, 'sam');
    expect(AccountAsk.read('from the lease in my drive, when is rent due')!.file, 'lease');
    expect(AccountAsk.read('use the online model to summarize my last email')!.where, AskWhere.online);
  });

  testWidgets('the notice names the provider, and a custom address must be confirmed', (tester) async {
    await tester.runAsync(() async {
      await settings.setProvider('custom');
      await settings.setModel('m');
      await settings.setBaseUrl('https://models.example.test/v1');
    });
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HaleyAccountModelSwitch(model: model))));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.textContaining('models.example.test'), findsWidgets);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    expect((await model.state()).on, isFalse);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });
}

class _Media extends HaleyGoogleMedia {
  _Media(HaleyAccounts a) : super(accounts: a);
  @override
  Future<({List<DriveHit> hits, String? error})> search(String words, {int limit = 5}) async =>
      (hits: [(id: '1', name: 'Budget', type: 'text/plain', modified: null)], error: null);
  @override
  Future<({String? text, String? error})> read(DriveHit hit, {int chars = 24000}) async => (text: file, error: null);
  @override
  Future<({List<YouTubeList> items, String? error})> youtube({required bool subscriptions, int limit = 25}) async =>
      (items: [(id: '1', title: tube)], error: null);
}
