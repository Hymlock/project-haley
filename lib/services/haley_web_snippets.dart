import 'package:http/http.dart' as http;

/// Plain web search results (titles and snippets) as a further source when the first one
/// does not have the answer (owner, Dec 6: "It should be checking multiple sources if it
/// can't find the information"). Runs only while Online features are on.
final class HaleyWebSnippets {
  HaleyWebSnippets({http.Client? client}) : _client = client ?? http.Client();

  static final HaleyWebSnippets instance = HaleyWebSnippets();

  final http.Client _client;

  /// Up to [limit] result snippets; empty when this provider could not answer.
  Future<List<String>> search(String query, {int limit = 5}) async =>
      (await searchResult(query, limit: limit)).items;

  /// HTTP receipt separated from the search evidence. A provider can reply
  /// without giving usable results; that does not mean the phone is offline.
  Future<({List<String> items, int? status})> searchResult(String query, {int limit = 5}) async {
    try {
      final r = await _client.get(
        Uri.https('html.duckduckgo.com', '/html/', {'q': query}),
        headers: const {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36',
        },
      ).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200) return (items: const <String>[], status: r.statusCode);
      return (items: parse(r.body, limit: limit), status: r.statusCode);
    } on Object {
      return (items: const <String>[], status: null);
    }
  }

  static List<String> parse(String page, {int limit = 5}) {
    final out = <String>[];
    // Each result's title and its snippet together: the title often holds the name and
    // street ("Dairy Queen, 19158 Seneca Trail, ...") while the snippet is sales talk.
    final titles = [
      for (final t in RegExp(r'class="result__a"[^>]*>(.*?)</a>', dotAll: true).allMatches(page)) _plain(t.group(1) ?? ''),
    ];
    var i = -1;
    for (final m in RegExp(r'class="result__snippet"[^>]*>(.*?)</a>', dotAll: true).allMatches(page)) {
      i++;
      final body = _plain(m.group(1) ?? '');
      final text = i < titles.length && titles[i].isNotEmpty ? '${titles[i]}. $body' : body;
      if (text.length > 20) out.add(text);
      if (out.length >= limit) break;
    }
    return out;
  }

  static String _plain(String html) => html
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#x27;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String _words(String text) => text.toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ').trim();

  /// Only evidence that identifies the place, its town, and its exact street
  /// or building number. Never attach another branch's search snippet.
  static List<String> forListing(List<String> snippets, {
    required String place, required String town, required String address,
  }) {
    final keys = [place, town, address].map(_words).toList();
    if (keys.any((k) => k.isEmpty)) return const [];
    return snippets.where((s) {
      final line = ' ${_words(s)} ';
      return keys.every((k) => line.contains(' $k '));
    }).toList();
  }

  /// One consistent North American phone number, kept as first written.
  static String? phone(List<String> snippets) {
    final numbers = <String, String>{};
    final number = RegExp(r'(?:\+?1[ .-]?)?\(?\b\d{3}\)?[ .-]\d{3}[ .-]\d{4}\b');
    for (final s in snippets) {
      for (final m in number.allMatches(s)) {
        final display = m[0]!.trim();
        final digits = display.replaceAll(RegExp(r'\D'), '');
        final id = digits.length == 11 && digits.startsWith('1') ? digits.substring(1) : digits;
        numbers.putIfAbsent(id, () => display);
      }
    }
    return numbers.length == 1 ? numbers.values.single : null;
  }

  /// The street a web listing gives for building [number] ("1976 Jefferson St N, ..."),
  /// when at least two results agree or only one states it. Null when none does.
  static String? street(List<String> snippets, String number) {
    if (number.isEmpty) return null;
    final at = RegExp('\\b${RegExp.escape(number)} ([A-Z][A-Za-z0-9 .]{2,40}?)(?:,| in )');
    final seen = <String, int>{};
    for (final s in snippets) {
      final m = at.firstMatch(s);
      if (m != null) seen.update(m.group(1)!.trim(), (n) => n + 1, ifAbsent: () => 1);
    }
    if (seen.isEmpty) return null;
    final ranked = seen.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return ranked.length == 1 || ranked.first.value > ranked[1].value ? ranked.first.key : null;
  }

  /// The street address a web listing gives for [place] in [town] ("19158 Seneca Trail"),
  /// taken only from a result that names the place, the town and a numbered street, so a
  /// search page that merely repeats the question does not count. Null when none does.
  static String? listingIn(List<String> snippets, String place, String town) {
    final street = RegExp(r'\b(\d{2,6} [A-Z][A-Za-z0-9. ]{2,40}?)(?:,| in | - )');
    final found = <String, String>{};
    for (final s in forListing(snippets, place: place, town: town, address: town)) {
      final item = street.firstMatch(s)?.group(1)?.trim();
      if (item != null) found.putIfAbsent(_words(item), () => item);
    }
    return found.length == 1 ? found.values.single : null;
  }

  /// Daily opening hours stated in [snippets] as minutes from midnight (open, close), or
  /// (0, 1440) for "open 24 hours". Null when no snippet states them plainly.
  static (int, int)? hours(List<String> snippets) {
    final options = <(int, int)>{};
    final range = RegExp(
        r'\b(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?\s*(?:-|–|—|to|until)\s*(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?',
        caseSensitive: false);
    for (final s in snippets) {
      final low = s.toLowerCase();
      if (!RegExp(r'\b(?:hours|open|opening|mon|daily|sun)\b').hasMatch(low)) continue;
      if (RegExp(r'\bopen 24 hours\b|\b24 hours a day\b|\b24/7\b').hasMatch(low)) {
        options.add((0, 1440));
        continue;
      }
      for (final m in range.allMatches(low)) {
        final fromHalf = m.group(3), toHalf = m.group(6);
        var from = int.parse(m.group(1)!), to = int.parse(m.group(4)!);
        final fromMin = int.tryParse(m.group(2) ?? '') ?? 0, toMin = int.tryParse(m.group(5) ?? '') ?? 0;
        // "6.00-23.00" is a 24-hour clock; "6 am - 11 pm" is not. Bare "9-5" is too vague to trust.
        if (fromHalf == null && toHalf == null && m.group(2) == null) continue;
        if (from > 24 || to > 24 || fromMin > 59 || toMin > 59) continue;
        if (fromHalf != null) from = from % 12 + (fromHalf.startsWith('p') ? 12 : 0);
        if (toHalf != null) to = to % 12 + (toHalf.startsWith('p') ? 12 : 0);
        var open = from * 60 + fromMin, close = to * 60 + toMin;
        if (close <= open) close += 1440;
        if (close - open < 120) continue; // not a store's day
        options.add((open, close));
        break;
      }
    }
    return options.length == 1 ? options.single : null;
  }
}
