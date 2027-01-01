import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/haley_web_pages.dart';
import 'package:private_agent/services/jarvis_tools_service.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.reloadFlags();
  });

  test('off is not a connection failure and dispatches nothing', () async {
    final tools = JarvisToolsService.forWebTest(MockClient((_) async {
      fail('no request may run while Online is off');
    }), () => false);
    expect(await tools.searchWeb('example'), JarvisToolsService.webOff);
  });

  test('empty reply, HTTP failure and no reply remain distinct', () async {
    var mode = 200;
    final tools = JarvisToolsService.forWebTest(MockClient((_) async {
      if (mode == 0) throw http.ClientException('synthetic no reply');
      return http.Response('{}', mode);
    }), () => true);
    expect(await tools.searchWeb('example'), JarvisToolsService.webEmpty);
    mode = 503;
    expect(await tools.searchWeb('example'), JarvisToolsService.webProviderError);
    mode = 0;
    expect(await tools.searchWeb('example'), JarvisToolsService.webNoResponse);
  });

  test('the search status is not spun into a weather result', () async {
    final service = AiService.instance;
    expect(await service.answerWithToolResult(userQuestion: 'what is the weather in London',
      toolResult: JarvisToolsService.webNoResponse), JarvisToolsService.webNoResponse);
  });

  test('turning Online off while providers answer withholds the result', () async {
    var online = true;
    final tools = JarvisToolsService.forWebTest(MockClient((_) async {
      online = false;
      return http.Response('{}', 200);
    }), () => online);
    expect(await tools.searchWeb('example'), JarvisToolsService.webOff);
  });

  test('a search without the answer is followed by the pages themselves, once', () async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true, 'ai_provider': 'openai'});
    await SettingsService.instance.init();
    await SettingsService.instance.refresh();
    final ai = AiService.instance;
    addTearDown(() { ai.onlineForTest = null; ai.readWebForTest = null; });
    final asked = <String>[], read = <String>[];
    ai.onlineForTest = (m) async {
      expect(m.toString(), isNot(contains('older local conversation fixture')));
      asked.add('${m.last['content']}');
      return asked.last.contains('Verstappen') ? 'Max Verstappen won in Abu Dhabi.' : 'MISSING.';
    };
    ai.readWebForTest = (q) async { read.add(q); return 'PAGE f1.example:\nAbu Dhabi 06 Dec Max Verstappen'; };
    const found = 'RECENT WEB NEWS & UPDATES:\n- Antonelli third in Mexico';
    expect(await ai.answerWithToolResult(
      userQuestion: 'who won the last race', toolResult: found,
      history: const [{'role': 'assistant', 'content': 'older local conversation fixture'}],
    ), 'Max Verstappen won in Abu Dhabi.');
    expect((asked.length, read.length), (2, 1));
    // The first round had it: nothing more is read.
    asked.clear(); read.clear();
    expect(await ai.answerWithToolResult(userQuestion: 'who won the last race', toolResult: '$found, Verstappen first'), contains('Verstappen'));
    expect((asked.length, read.length), (1, 0));
    // No page could be read and the model still says the one word: it is never spoken.
    ai.readWebForTest = (q) async => null;
    expect(await ai.answerWithToolResult(userQuestion: 'who won the last race', toolResult: found), isNot(contains('MISSING')));
    // A sentence and then the word (a small model, Dec 31): still the second round, never spoken.
    asked.clear(); read.clear();
    ai.readWebForTest = (q) async { read.add(q); return null; };
    ai.onlineForTest = (m) async { asked.add('${m.last['content']}'); return 'The provided data does not explain why the sky is blue. MISSING'; };
    final sky = await ai.answerWithToolResult(userQuestion: 'why is the sky blue', toolResult: found);
    expect(sky, isNot(contains('MISSING')));
    expect(read.length, 1);
    // Not a web search (weather, a battery reading): the question is sent nowhere.
    ai.readWebForTest = (q) async => fail('not a web search');
    ai.onlineForTest = (_) async => 'It is mild.';
    await ai.answerWithToolResult(userQuestion: 'how is it outside', toolResult: 'Weather observation: 14 C.');
  });

  test('pages: results are opened, one a site, and never anything on the home network', () async {
    final opened = <String>[];
    final tools = JarvisToolsService.forWebTest(MockClient((r) async {
      opened.add(r.url.host);
      const html = {'content-type': 'text/html'};
      return switch (r.url.host) {
        'html.duckduckgo.com' => http.Response(
            '<a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.races.com%2Fresults&amp;rut=1">x</a>'
            '<a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fhop.com%2F&amp;rut=1">x</a>', 200, headers: html),
        'www.bing.com' => http.Response('<item><title>a</title><link>https://races.com/other</link></item>'
            '<item><title>b</title><link>https://192.168.1.1/admin</link></item><item><title>c</title><link>http://plain.com/</link></item>', 200, headers: html),
        'hop.com' => http.Response('', 302, headers: {'location': 'https://router.local/secret'}),
        'www.races.com' => http.Response('<script>bad()</script><nav>menu</nav><table><tr><td>Abu Dhabi</td><td>06 Dec</td><td>Max Verstappen</td></tr>'
            '${'<tr><td>an earlier race and its winner</td></tr>' * 5}</table>', 200, headers: html),
        _ => fail('opened ${r.url}'),
      };
    }), () => true);
    final text = await tools.readWeb('who won the last race');
    expect(text, allOf(startsWith('PAGE www.races.com:\nAbu Dhabi 06 Dec Max Verstappen'), isNot(contains('menu')), isNot(contains('bad()'))));
    expect(opened.toSet(), {'html.duckduckgo.com', 'www.bing.com', 'www.races.com', 'hop.com'});
    for (final no in ['http://a.com/', 'https://localhost/', 'https://10.0.0.1/', 'https://a.com:8443/', 'https://u:p@a.com/', 'https://nas.lan/', 'https://a.com/x.pdf']) {
      expect(HaleyWebPages.safe(Uri.parse(no)), isFalse, reason: no);
    }
  });

  test('pages: Online turned off stops the second round', () async {
    final tools = JarvisToolsService.forWebTest(MockClient((_) async => fail('nothing may be sent')), () => false);
    expect(await tools.readWeb('anything'), isNull);
  });

  test('a long page keeps the parts about the question', () {
    final long = '${'Filler words here. ' * 200}The winner of the Abu Dhabi race was Verstappen on 6 December. ${'More filler. ' * 400}';
    final kept = HaleyWebPages.passages(long, 'who won the Abu Dhabi race', 1500);
    expect(kept.length, lessThan(1600));
    expect(kept, contains('Verstappen'));
  });
}
