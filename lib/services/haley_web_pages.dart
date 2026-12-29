import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/screen_node.dart';
import 'haley_lookups.dart';
import 'haley_screen_help.dart';
import 'screen_automation_service.dart';
import 'settings_service.dart';

/// The second round of a web lookup: when the headlines and snippets do not hold the answer, the
/// pages the searches found are opened and read (owner, Dec 6: "It should be checking multiple
/// sources if it can't find the information"; owner's phone, Dec 12: the first result was the
/// page with the winner on it, and nobody opened it).
final class HaleyWebPages {
  HaleyWebPages(this._client, this._allowed);

  final http.Client _client;

  /// Asked before every request, so turning Online off stops a lookup under way.
  final bool Function() _allowed;

  static const pages = 3, perPage = 5000;
  static const _most = 1500000;
  static const agent = 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36';

  /// What the best pages for [question] say, each named by its site; null when none could be read.
  Future<String?> read(String question) async {
    final found = await Future.wait([if (HaleyLookups.on('duckduckgo')) _duck(question), if (HaleyLookups.on('bingnews')) _bing(question)]);
    final links = <Uri>[], sites = <String>{};
    for (var i = 0; i < 6; i++) {
      for (final list in found) {
        // One page from each site: several sources, not one source several times.
        if (i < list.length && safe(list[i]) && sites.add(list[i].host.replaceFirst('www.', ''))) links.add(list[i]);
      }
    }
    final texts = await Future.wait([for (final u in links.take(pages + 2)) _page(u)]);
    final out = <String>[];
    for (var i = 0; i < texts.length && out.length < pages; i++) {
      final best = passages(texts[i], question, perPage);
      if (best.length > 80) out.add('PAGE ${links[i].host}:\n$best');
    }
    return out.isEmpty ? null : out.join('\n\n');
  }

  /// A production foreground fetch is tied to the protected visible-text
  /// snapshot. Use its window token for the address-bar read, never its raw
  /// contents for narration or a summary.
  static Future<({bool browser, String host, String text})> visibleFront(
    List<String> lines, {
    required bool Function() active,
    String? expectedWindow,
    http.Client Function()? createClient,
  }) async {
    const none = (browser: false, host: '', text: '');
    final settings = SettingsService.instance;
    final visible = lines.join('\n');
    try {
      await settings.reloadFlags();
      final epoch = settings.onlineTurn;
      bool allowed() => active() && settings.onlineAllowed &&
          !settings.localFirstPrivacyMode && settings.onlineTurn == epoch;
      Future<Map<String, Object?>?> check() =>
          HaleyScreenHelp.channel.invokeMapMethod<String, Object?>(
            'screenHelp', {'readText': true},
          ).timeout(const Duration(milliseconds: 2700));
      if (!allowed()) return none;
      final first = await check();
      final window = first?['window'];
      if (!allowed() || first?['status'] != 'ok' || window is! String ||
          window.isEmpty || first?['text'] != visible ||
          (expectedWindow != null && expectedWindow != window)) return none;
      bool sameWindow(Map<String, Object?>? now) => allowed() &&
          now?['status'] == 'ok' && now?['window'] == window && now?['text'] == visible;
      final nodes = await ScreenAutomationService.instance.readScreen(formWindow: window);
      if (!allowed() || !sameWindow(await check())) return none;
      final page = await front(lines, nodes: nodes, active: allowed, createClient: createClient);
      await settings.reloadFlags();
      return allowed() && sameWindow(await check()) ? page : none;
    } on Object {
      return none;
    }
  }

  /// The whole page in the browser in front, when it can be had without the owner's sign-in and is
  /// the page they see: some of [visible] has to stand in it. Null: only the screen is there.
  /// [browser] tells whether a browser's address was in front at all.
  static Future<({bool browser, String host, String text})> front(List<String> visible, {
    List<ScreenNode>? nodes, http.Client Function()? createClient, bool Function()? active,
  }) async {
    const none = (browser: false, host: '', text: '');
    bool current() => active?.call() ?? true;
    final settings = SettingsService.instance;
    final epoch = settings.onlineTurn;
    bool mayFetch() => current() && settings.onlineAllowed &&
        !settings.localFirstPrivacyMode && settings.onlineTurn == epoch;
    try {
      if (!current()) return none;
      final source = nodes ?? await ScreenAutomationService.instance.readScreen();
      if (!current()) return none;
      final bar = barAddress([for (final n in source) (id: n.viewId, text: n.text)]);
      final at = bar == null ? null : Uri.tryParse(bar.contains('://') ? bar : 'https://$bar');
      if (at == null) return none;
      if (!mayFetch() || personal(at)) return (browser: true, host: at.host, text: '');
      final client = createClient?.call() ?? http.Client();
      try {
        final raw = await HaleyWebPages(client, mayFetch)._get(at,
            scope: (to) => to.origin == at.origin && !personal(to));
        if (!mayFetch()) return none;
        final text = main(raw);
        return (browser: true, host: at.host, text: same(text, visible) ? text : '');
      } finally {
        client.close();
      }
    } on Object {
      return none;
    }
  }

  static final _address = RegExp(r'(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s<>"]*)?', caseSensitive: false);

  /// The address in a browser's own bar; words elsewhere on the screen are never taken for one.
  static String? barAddress(List<({String id, String text})> nodes) {
    for (final n in nodes) {
      if (!RegExp(r'(?:url_bar|location_bar|url_field|address_bar|toolbar_url|omnibar|url_text|mozac_browser_toolbar)', caseSensitive: false).hasMatch(n.id)) continue;
      final t = n.text.trim(), m = _address.matchAsPrefix(t);
      if (m != null && m.end == t.length) return t;
    }
    return null;
  }

  /// An address that does something or belongs to one person is never opened a second time.
  static bool personal(Uri u) =>
      // What is asked after the "?" can be anybody's; only the marks of where a visitor came from are nothing.
      u.queryParameters.keys.any((k) => !RegExp(r'^(?:utm_\w+|fbclid|gclid|ref|amp)$').hasMatch(k)) ||
      // Short parts of the address: "/reset-password" and "/accept-invite", not "/how-to-reset-your-router".
      u.path.toLowerCase().contains('token') ||
      u.pathSegments.any((part) {
        final words = part.toLowerCase().split(RegExp('[-_.]'));
        return words.length <= 3 && _acts.hasMatch(words.first) || words.length == 2 && _acts.hasMatch(words.last);
      });

  static final _acts = RegExp(r'^(?:o?auth2?$|session|passw|reset|verif|confirm|unsubscri|log(?:in|out|off)|sign(?:in|out|up)?$|log$|checkout|cart$|basket$|myaccount|accounts?$|inbox|signature|'
      r'accept|approv|activat|invit|delet|remov|cancel|pay$|payments?$|orders?$|magic|secret|shared?$|forgot)');

  /// The article of a page without its menus, or all its words where nothing is marked.
  static String main(String html) {
    for (final tag in const ['article', 'main']) {
      final found = [for (final (a, b) in _spans(html, '<$tag', '</$tag>')) plain(html.substring(a, b))]..sort((a, b) => b.length.compareTo(a.length));
      if (found.isNotEmpty && found.first.length > 800) return found.first;
    }
    return plain(html);
  }

  /// Every stretch from [open] to the next [close]. One walk through the page, whatever is in it: a
  /// pattern would start over at each tag that is never closed.
  static List<(int, int)> _spans(String html, String open, String close) {
    final out = <(int, int)>[];
    final start = RegExp(open == '<!--' ? open : '$open(?![a-z0-9-])', caseSensitive: false), stop = RegExp(close, caseSensitive: false);
    var i = 0;
    for (final m in start.allMatches(html)) {
      if (m.start < i) continue; // inside the last one
      final end = stop.allMatches(html, m.end).firstOrNull;
      if (end == null) break;
      out.add((m.start, i = end.end));
    }
    return out;
  }

  static String _without(String html, String open, String close) {
    final out = StringBuffer();
    var at = 0;
    for (final (a, b) in _spans(html, open, close)) {
      out..write(html.substring(at, a))..write(' ');
      at = b;
    }
    out.write(html.substring(at));
    return '$out';
  }

  /// The fetched words are the page on the screen: enough of its longer lines stand in them.
  static bool same(String text, List<String> visible) {
    String bare(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
    if (text.length < 300) return false;
    final all = bare(text), lines = {for (final v in visible.expand((v) => v.split('\n'))) if (v.trim().length >= 25) bare(v)};
    final hits = lines.where((l) => all.contains(l.length > 80 ? l.substring(0, 80) : l)).length;
    return hits > 0 && hits * 4 >= lines.length;
  }

  Future<List<Uri>> _duck(String q) async => duckLinks(await _get(Uri.https('html.duckduckgo.com', '/html/', {'q': q})));
  Future<List<Uri>> _bing(String q) async => bingLinks(await _get(Uri.https('www.bing.com', '/search', {'q': q, 'format': 'rss'})));
  Future<String> _page(Uri u) async => plain(await _get(u));

  static List<Uri> duckLinks(String page) => [
        for (final m in RegExp(r'class="result__a"[^>]*?href="([^"]+)"').allMatches(page))
          if (Uri.tryParse('https:${m[1]!.replaceAll('&amp;', '&')}')?.queryParameters['uddg'] case final String to) ?Uri.tryParse(to),
      ];

  static List<Uri> bingLinks(String rss) => [
        for (final m in RegExp(r'<item>[\s\S]*?<link>(.*?)</link>').allMatches(rss)) ?Uri.tryParse(m[1]!.replaceAll('&amp;', '&').trim()),
      ];

  /// Only an ordinary public site: never an address, the home network or another port.
  static bool safe(Uri u) => public(u) && !RegExp(r'\.(?:pdf|zip|apk|exe|jpe?g|png|gif|webp|mp[34])$').hasMatch(u.path.toLowerCase());

  /// [safe], and a file is welcome.
  static bool public(Uri u) =>
      u.scheme == 'https' && !u.hasPort && u.userInfo.isEmpty &&
      RegExp(r'^(?:[a-z0-9-]+\.)+[a-z]{2,}$').hasMatch(u.host.toLowerCase()) &&
      !RegExp(r'\.(?:local|lan|home|internal|localhost|test|arpa|onion)$').hasMatch(u.host.toLowerCase());

  Future<String> _get(Uri first, {bool Function(Uri)? scope}) async {
    var at = first;
    try {
      // Followed by hand, so a page cannot send the phone somewhere a search result may not.
      for (var hop = 0; hop < 4; hop++) {
        if (!_allowed() || !safe(at) || scope?.call(at) == false || HaleyLookups.refuses(at.host) != null) return '';
        final ask = http.Request('GET', at)
          ..followRedirects = false
          ..headers['User-Agent'] = agent;
        final r = await _client.send(ask).timeout(const Duration(seconds: 5));
        if (!_allowed()) return '';
        final to = r.headers['location'];
        if (r.statusCode >= 300 && r.statusCode < 400 && to != null) {
          at = at.resolve(to);
          continue;
        }
        final type = r.headers['content-type'] ?? 'text/html';
        if (r.statusCode != 200 || !RegExp('text|html|xml').hasMatch(type)) return '';
        final bytes = <int>[];
        await for (final part in r.stream.timeout(const Duration(seconds: 5))) {
          if (!_allowed()) return '';
          final left = _most - bytes.length;
          if (part.length > left) {
            if (scope != null) return ''; // not a complete selected page
            bytes.addAll(part.take(left));
            break;
          }
          bytes.addAll(part);
        }
        return utf8.decode(bytes, allowMalformed: true);
      }
    } on Object {
      // This page gives nothing; the others still may.
    }
    return '';
  }

  /// The words of a page, a row or paragraph to a line.
  static String plain(String html) => const ['script', 'style', 'noscript', 'svg', 'nav', 'footer', 'form', 'template']
      .followedBy(const ['<!--'])
      .fold(html, (h, tag) => tag == '<!--' ? _without(h, tag, '-->') : _without(h, '<$tag', '</$tag>'))
      .replaceAll(RegExp(r'</(?:p|div|li|tr|h\d|section|article|table)>|<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^<>]+>'), ' ')
      .replaceAll('&nbsp;', ' ').replaceAll('&quot;', '"').replaceAll(RegExp('&#(?:0?39|x27);|&[rl]squo;'), "'")
      .replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'[^\S\n]+'), ' ')
      .replaceAll(RegExp(r' ?\n[\s]*'), '\n')
      .trim();

  static final _small = RegExp(r'^(?:who|what|when|where|which|how|why|the|and|for|was|were|are|did|does|has|have|most|recent|latest|last|tell|about|that|this|with|from|you|can|find|out)$');

  /// The parts of [text] closest to the question, in the page's own order, at most [most] long.
  static String passages(String text, String question, int most) {
    if (text.length <= most) return text;
    final words = {
      for (final w in question.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)))
        if (w.length > 2 && !_small.hasMatch(w)) w,
    };
    const size = 500;
    final blocks = <({int at, String text, double score})>[];
    for (var i = 0; i < text.length; i += size) {
      final part = text.substring(i, i + size > text.length ? text.length : i + size), low = part.toLowerCase();
      var score = 0.0;
      for (final w in words) {
        if (low.contains(w)) score += 1;
      }
      // Dates and results are what a lookup is mostly for.
      score += RegExp(r'\b\d').allMatches(part).length.clamp(0, 10) / 10;
      blocks.add((at: i, text: part, score: score));
    }
    final ranked = [...blocks]..sort((a, b) => b.score != a.score ? b.score.compareTo(a.score) : a.at.compareTo(b.at));
    final keep = ranked.take(most ~/ size).toList()..sort((a, b) => a.at.compareTo(b.at));
    final out = StringBuffer();
    for (var i = 0; i < keep.length; i++) {
      if (i > 0 && keep[i].at != keep[i - 1].at + size) out.write(' ... ');
      out.write(keep[i].text);
    }
    return out.toString();
  }
}
