import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:private_agent/models/screen_node.dart';
import 'package:private_agent/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/haley_read_aloud.dart';
import 'package:private_agent/services/haley_screen_only.dart';
import 'package:private_agent/services/haley_web_download.dart';
import 'package:private_agent/services/haley_web_pages.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> online() async {
    SharedPreferences.setMockInitialValues({'haley_online_allowed': true});
    await SettingsService.instance.init();
    await SettingsService.instance.reread();
  }
  final pageNodes = [ScreenNode.fromMap({
    'viewId': 'com.android.chrome:id/url_bar', 'text': 'https://news.example.com/river',
  })];
  final story = [for (var i = 0; i < 30; i++) 'Sentence number $i of the long story about the river.'].join(' ');

  test('the article is taken without the menus, and only when it is the page that is seen', () {
    final text = HaleyWebPages.main('<nav>Home Shop</nav><div>Cookies</div><article><p>$story</p></article><footer>Legal</footer>');
    expect(text, startsWith('Sentence number 0'));
    expect(text, isNot(contains('Cookies')));
    expect(HaleyWebPages.same(text, ['Menu', 'Sentence number 3 of the long story about the river.']), isTrue);
    expect(HaleyWebPages.same(text, ['Sign in to go on reading this story today']), isFalse);
    expect(HaleyWebPages.same(text, ['Menu']), isFalse);
  });

  test('an address that acts or belongs to one person is not opened again', () {
    for (final u in ['https://a.com/logout', 'https://a.com/unsubscribe?x=1', 'https://a.com/p?token=9', 'https://mail.a.com/inbox/4', 'https://a.com/x?code=1', 'https://a.com/story?id=7', 'https://a.com/invite/3', 'https://a.com/orders/3', 'https://a.com/reset-password', 'https://a.com/users/sign_in', 'https://a.com/password-reset/x9', 'https://a.com/accept-invite/x9', 'https://a.com/invites/x9', 'https://a.com/confirmation/x9']) {
      expect(HaleyWebPages.personal(Uri.parse(u)), isTrue, reason: u);
    }
    for (final u in ['https://news.example.com/2026/river-story?utm_source=x', 'https://a.com/author/jane', 'https://a.com/how-to-reset-your-router', 'https://a.com/best-password-managers', 'https://a.com/the-secret-of-rivers', 'https://a.com/signs-of-spring']) {
      expect(HaleyWebPages.personal(Uri.parse(u)), isFalse, reason: u);
    }
  });

  test('a public read does not follow redirects outside the selected public page scope', () async {
    await online();
    for (final target in ['https://other.example/river', 'https://news.example.com/account']) {
      final asked = <String>[];
      final answer = await HaleyWebPages.front([story.split('. ').first], nodes: pageNodes,
        createClient: () => MockClient((request) async {
          asked.add(request.url.toString());
          return asked.length == 1
              ? http.Response('', 303, headers: {'location': target})
              : http.Response('<article>${story}</article>', 200);
        }),
      );
      expect(asked, ['https://news.example.com/river']);
      expect(answer.text, isEmpty);
    }
  });

  test('a current read can follow an ordinary same-origin public page and get the full text', () async {
    await online();
    final asked = <String>[];
    final answer = await HaleyWebPages.front([story.split('. ').first], nodes: pageNodes,
      createClient: () => MockClient((request) async {
        asked.add(request.url.toString());
        return asked.length == 1
            ? http.Response('', 302, headers: {'location': '/long-story'})
            : http.Response('<article><p>$story</p></article>', 200);
      }),
    );
    expect(asked, ['https://news.example.com/river', 'https://news.example.com/long-story']);
    expect(answer.text, contains('Sentence number 29'));
  });

  for (final changeAt in [0, 2, 3]) {
    test('foreground browser read is bound to the guarded window ($changeAt)', () async {
      await online();
      const channel = MethodChannel('com.privateagent/accessibility');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var checks = 0, reads = 0, visits = 0;
      final visible = story.split('. ').first;
      messenger.setMockMethodCallHandler(channel, (c) async {
        if (c.method == 'screenHelp') {
          checks++;
          return {
            'status': 'ok',
            'window': checks == changeAt ? '12:synthetic.browser' : '11:synthetic.browser',
            'text': visible,
          };
        }
        if (c.method == 'dumpScreen') {
          reads++;
          expect(c.arguments, {'formWindow': '11:synthetic.browser'});
          return [{'viewId': 'synthetic.browser:id/url_bar', 'text': 'https://news.example.com/river'}];
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final result = await HaleyWebPages.visibleFront([visible], expectedWindow: '11:synthetic.browser',
        active: () => true,
        createClient: () => MockClient((_) async {
          visits++;
          return http.Response('<article><p>$story</p></article>', 200);
        }),
      );
      expect(reads, 1);
      expect(visits, changeAt == 2 ? 0 : 1);
      expect(result.text, changeAt == 0 ? contains('Sentence number 29') : isEmpty);
    });
  }

  test('a stopped public page read cannot make another request, or fetch at all if already stopped', () async {
    await online();
    final asked = <String>[];
    var active = true;
    http.Client make() => MockClient((request) async {
      asked.add(request.url.toString());
      active = false;
      return http.Response('', 302, headers: {'location': 'https://news.example.com/river-part-two'});
    });
    final answer = await HaleyWebPages.front([story.split('. ').first], nodes: pageNodes,
      active: () => active, createClient: make);
    expect(answer.text, isEmpty);
    expect(asked, ['https://news.example.com/river']);
    asked.clear();
    await HaleyWebPages.front([story.split('. ').first], nodes: pageNodes, active: () => false, createClient: make);
    expect(asked, isEmpty);
  });

  test('a page made to be slow is not', () {
    for (final bad in ['<article ', '<main>', '<script ', '<', '<!--', '<a ', '<a href="x" ', '<a href="']) {
      final page = bad * (1500000 ~/ bad.length);
      final t = Stopwatch()..start();
      HaleyWebPages.main(page);
      HaleyWebDownload.links(page, Uri.parse('https://a.com/'), RegExp('pdf'));
      expect(t.elapsed, lessThan(const Duration(seconds: 8)), reason: bad);
    }
    expect(HaleyWebPages.plain('a<script>x</script>b<!-- c -->d<navy>e</navy><NAV>f</NAV>\u0130g'), 'a b d e \u0130g');
    expect(HaleyWebPages.plain('<script>x <!-- y</script>the text<!-- c -->'), 'the text');
  });

  test('"read this web page" reads all of it, else says it is only the part that shows', () async {
    for (final (text, says) in [(story, 'Reading the page from example.com.'), ('', 'Reading the part of the page on the screen.')]) {
      var asked = 0;
      final spoken = <String>[];
      final r = HaleyReadAloud(online: () => true, screenText: () async => 'Only the top of the story.', page: (_) async {
        asked++;
        return (browser: true, host: 'example.com', text: text);
      }, reader: (_, [_]) async => #absent, speak: (t) async => spoken.add(t), stopSpeaking: () async {}, waitForQuiet: () async {});
      expect((await r.answer('read this website to me'))!.spoken, startsWith(says));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(spoken.join(' '), contains(text.isEmpty ? 'Only the top' : 'Sentence number 29'));
      asked = 0;
      await r.answer('read the screen');
      expect(asked, 0);
    }
  });

  test('a summary of a page is asked for in many ways', () {
    for (final s in ['summarize this website', 'summarize this web page for me', "what's this article about?", 'give me a summary of this page', 'Can you summarize the whole article']) {
      expect(HaleyScreenOnly.wantsScreenSummary(s), isTrue, reason: s);
    }
    expect(HaleyScreenOnly.wantsScreenSummary('what is this about'), isFalse);
    expect(HaleyScreenOnly.wantsScreenSummary('summarize my notes page on taxes'), isFalse);
  });
}
