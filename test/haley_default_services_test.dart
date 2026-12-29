// Connected accounts as the one place for outside services: each has a switch the online gate
// obeys, and the owner's default for each job is used when none is named.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/haley_account_route.dart';
import 'package:private_agent/services/haley_accounts.dart';
import 'package:private_agent/services/haley_chat_reply.dart';
import 'package:private_agent/services/haley_default_services.dart';
import 'package:private_agent/services/haley_lookups.dart';
import 'package:private_agent/services/haley_message_route.dart';
import 'package:private_agent/services/haley_online_gate.dart';
import 'package:private_agent/services/haley_undo.dart';
import 'package:private_agent/services/jarvis_tools_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:private_agent/services/system_control_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final s = SettingsService.instance;
  final defaults = HaleyDefaultServices.instance = HaleyDefaultServices(installed: () async => [
        (label: 'Google Maps', package: 'com.google.android.apps.maps'),
        (label: 'Waze', package: 'com.waze'),
        (label: 'Spotify', package: 'com.spotify.music'),
        (label: 'Pandora', package: 'com.pandora.android'),
        (label: 'Camera', package: 'com.cam'),
      ]);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, HaleyChatReply.keyOn: true});
    messenger.setMockMethodCallHandler(const MethodChannel('haley/chat'), (call) async => switch (call.method) {
          'status' => {'on': true, 'reader': true, 'count': 0, 'control': true},
          'apps' => [
              {'package': 'com.facebook.orca', 'app': 'Messenger', 'sure': true, 'sms': false, 'read': true, 'reply': true, 'hands': true},
              {'package': 'com.discord', 'app': 'Discord', 'sure': true, 'sms': false},
            ],
          _ => {'status': 'OK'},
        });
    await (await SharedPreferences.getInstance()).setString(HaleyChatReply.keyReply, 'com.facebook.orca');
    await (await SharedPreferences.getInstance()).setString(HaleyChatReply.keyRead, 'com.facebook.orca');
    await s.init();
  });
  setUp(() async {
    for (final l in HaleyLookups.all) {
      await s.setServiceOn(l.id, true);
    }
    for (final k in DefaultKind.values) {
      await s.setDefaultService(k.name, '');
    }
  });

  test('every outside address with no account in the source has a row, and no host is in two', () {
    final hosts = [for (final l in HaleyLookups.all) ...l.hosts];
    expect(hosts.toSet().length, hosts.length);
    // Found the same way the inventory was made. Each host not in HaleyLookups is an account, a key,
    // a link the owner opens, or set up in its own row; a new one fails here until it has a place.
    const elsewhere = {
      'accounts.google.com', 'oauth2.googleapis.com', 'openidconnect.googleapis.com', 'www.googleapis.com', 'mail.google.com',
      'login.microsoftonline.com', 'outlook.office.com', 'www.youtube.com', 'calendar.google.com', 'play.google.com', 'wa.me', 'waze.com',
      'api.deepseek.com', 'api.openai.com', 'generativelanguage.googleapis.com', 'api.x.ai', 'openrouter.ai', 'integrate.api.nvidia.com',
      'api.telegram.org', 'homeassistant.local', 'speech.platform.bing.com', 'registry.modelcontextprotocol.io', 'huggingface.co', 'github.com', 'api.github.com',
      // Privacy and Terms are opened in the external browser only by an owner tap.
      'hymlock.github.io',
      'privateagent.local', 'en-word.net', 'connectivitycheck.gstatic.com', 'www.w3.org', 'schemas.openxmlformats.org', 'purl.org', 'schemas.android.com',
    };
    final found = <String>{};
    final address = RegExp(r"(?:https?|wss?)://([A-Za-z0-9.-]+\.[a-z]{2,})|Uri\.https?\('([^']+)'");
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final m in address.allMatches(f.readAsStringSync())) {
        found.add((m[1] ?? m[2])!.toLowerCase());
      }
    }
    expect({for (final h in found) if (!hosts.contains(h) && !elsewhere.contains(h) && !h.contains('example')) h}, isEmpty);
    expect({for (final h in hosts) if (!found.contains(h)) h}, isEmpty, reason: 'a row for something no longer used');
  });

  test('a service that is off is refused at the gate, whoever asks', () async {
    final client = HaleyOnlineGate().createHttpClient(null);
    await s.setServiceOn('prices', false);
    expect(HaleyLookups.refuses('api.coingecko.com'), 'CoinGecko is off in Connected accounts.');
    expect(HaleyLookups.refuses('wttr.in'), isNull);
    await expectLater(client.getUrl(Uri.parse('https://api.coingecko.com/x')), throwsA(isA<SocketException>().having((e) => e.message, 'says', contains('CoinGecko is off'))));
    client.close();
  });

  test('web search asks the default first, the rest only when it has nothing, and never one that is off', () async {
    final asked = <String>[];
    var wiki = true;
    final tools = JarvisToolsService.forWebTest(MockClient((r) async {
      asked.add(r.url.host);
      if (r.url.host == 'en.wikipedia.org' && wiki) {
        return http.Response(r.url.path.contains('summary') ? '{"extract":"A tall tower."}' : '{"query":{"search":[{"title":"Tower"}]}}', 200);
      }
      return http.Response('{}', 200);
    }), () => true);
    await tools.searchWeb('eiffel tower');
    expect(asked.toSet(), containsAll(['en.wikipedia.org', 'html.duckduckgo.com', 'www.bing.com']));
    asked.clear();
    await defaults.choose(DefaultKind.search, 'wikipedia');
    expect(await tools.searchWeb('eiffel tower'), contains('A tall tower.'));
    expect(asked.toSet(), {'en.wikipedia.org'});
    asked.clear();
    wiki = false;
    await s.setServiceOn('bingnews', false);
    await tools.searchWeb('eiffel tower');
    expect(asked, contains('html.duckduckgo.com'));
    expect(asked, isNot(contains('www.bing.com')));
    for (final id in ['duckduckgo', 'wikipedia', 'googlenews', 'bingnews']) {
      await s.setServiceOn(id, false);
    }
    asked.clear();
    expect(await tools.searchWeb('eiffel tower'), JarvisToolsService.webServicesOff);
    expect(asked, isEmpty);
    await s.setServiceOn('weather', false);
    expect(await tools.getWeather('Boston'), contains('off in Connected accounts'));
  });

  test('defaults by voice, with undo', () async {
    final route = HaleyAccountRoute(accounts: HaleyAccounts());
    Future<String> say(String w) async {
      expect(route.wants(w), isTrue, reason: w);
      return (await route.answer(w))!.spoken;
    }
    expect(await say('Make Spotify my default music app'), contains('Spotify is your default'));
    expect(await say('set my default maps app to waze'), contains('Waze'));
    expect(await say('use google for my default maps'), contains('Google Maps'));
    expect(await say("what's my default music app?"), 'Music: Spotify.');
    expect(await say('use Messenger for messages by default'), contains('Messenger'));
    expect(await say('make Discord my default messaging app'), contains("can't use discord"));
    final marks = HaleyUndo.instance.marks;
    await say('set my default music app to pandora');
    expect(HaleyUndo.instance.marks, marks + 1, reason: 'undo has a way back');
    expect(await say('turn off the flight lookups'), contains('OpenSky is off'));
    expect(HaleyLookups.on('flights'), isFalse);
    for (final (words, row) in [('change my OpenAI key', 'service:openai'), ('connect my weather service', 'lookup:weather'), ('set up my home assistant address', 'service:home')]) {
      String? shown;
      HaleyAccountRoute.showService = (r) async => shown = r;
      await say(words);
      expect(shown, row, reason: words);
    }
    HaleyAccountRoute.showService = null;
    for (final other in ['use the flashlight', 'make a song', 'turn off the lights', 'change my ringtone', 'open voice settings', 'set an alarm for 6']) {
      expect(route.wants(other), isFalse, reason: other);
    }
  });

  test('a default that was uninstalled counts as none', () async {
    await defaults.choose(DefaultKind.music, 'com.gone');
    expect(await defaults.chosen(DefaultKind.music), isNull);
  });

  test('"message" goes by the default message app; "text" stays a text', () async {
    await HaleyChatReply.instance.learnNames();
    HaleyMessageRoute.findForTest = (n) async => n.toLowerCase() == 'sam' ? [const ContactHit(id: '1', name: 'Sam Lee', phone: '+15550100')] : const [];
    addTearDown(() => HaleyMessageRoute.findForTest = null);
    await defaults.choose(DefaultKind.message, 'com.facebook.orca');
    expect((await HaleyMessageRoute.answer('send a message to Sam saying on my way'))!.spoken, contains('Messenger'));
    HaleyMessageRoute.clear();
    expect((await HaleyMessageRoute.answer("message Sam I'm late"))!.spoken, contains('Messenger'));
    HaleyMessageRoute.clear();
    for (final text in ['text Sam that I got your message', 'send a text message to Sam saying hi']) {
      expect((await HaleyMessageRoute.answer(text))!.spoken, isNot(contains('Messenger')), reason: text);
      HaleyMessageRoute.clear();
    }
  });
}
