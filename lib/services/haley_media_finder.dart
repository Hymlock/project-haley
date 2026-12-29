// Finds a song or video the owner names ("This Must Be Love by Phil Collins")
// among candidates from the phone's library, by title, artist, album and file
// name, tolerating small mishearings. Pure Dart so it is tested directly.

class MediaCandidate {
  const MediaCandidate({
    required this.uri,
    this.title,
    this.artist,
    this.album,
    this.file,
    this.folder,
    this.kind = 'audio',
    this.durationMs = -1,
  });

  factory MediaCandidate.fromMap(Map<Object?, Object?> m) => MediaCandidate(
        uri: '${m['uri']}',
        title: _s(m['title']),
        artist: _s(m['artist']),
        album: _s(m['album']),
        file: _s(m['file']),
        folder: _s(m['folder']),
        kind: '${m['kind'] ?? 'audio'}',
        durationMs: (m['durationMs'] as num?)?.toInt() ?? -1,
      );

  static String? _s(Object? o) => o == null || '$o'.trim().isEmpty ? null : '$o'.trim();

  final String uri;
  final String? title;
  final String? artist;
  final String? album;
  final String? file;
  final String? folder;
  final String kind;
  final int durationMs;

  /// The title, or the file name without its extension.
  String get name => title ?? (file ?? 'Untitled').replaceFirst(RegExp(r'\.[A-Za-z0-9]{2,5}$'), '');
  String get spoken => artist == null ? name : '$name by $artist';
}

class MediaWanted {
  const MediaWanted(this.title, {this.artist, this.kind = 'any'});
  final String title;
  final String? artist;
  final String kind; // audio, video or any

  @override
  bool operator ==(Object other) => other is MediaWanted && other.title == title && other.artist == artist && other.kind == kind;
  @override
  int get hashCode => Object.hash(title, artist, kind);
  @override
  String toString() => 'MediaWanted($title, artist: $artist, kind: $kind)';
}

class HaleyMediaFinder {
  HaleyMediaFinder._();

  static const _stop = {'the', 'a', 'an', 'and', 'of', 'to', 'in', 'on', 'my', 'song', 'track', 'feat', 'ft', 'featuring', 'official', 'video', 'audio', 'remastered', 'remaster', 'version', 'mp3', 'm4a', 'flac', 'wav', 'mp4'};

  static String norm(String s) => s
      .toLowerCase()
      .replaceAll('&', ' and ')
      .replaceAll(RegExp(r"[’'`]"), '')
      .replaceAll(RegExp(r'\.[a-z0-9]{2,5}$'), '')
      .replaceAll(RegExp(r'[\(\[].*?[\)\]]'), ' ')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static List<String> words(String s) => [for (final w in norm(s).split(' ')) if (w.isNotEmpty && !_stop.contains(w)) w];

  /// Words to send to the library search (any may match; ranking happens here).
  static List<String> searchWords(MediaWanted q) => {...words(q.title), ...words(q.artist ?? '')}.toList();

  /// Edit distance, for misheard words ("luv" / "love").
  static int _lev(String a, String b) {
    if (a == b) return 0;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = [i, ...List<int>.filled(b.length, 0)];
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
      }
      prev = cur;
    }
    return prev[b.length];
  }

  static bool _close(String a, String b) {
    if (a == b) return true;
    if (a.length < 4 || b.length < 4) return false;
    return _lev(a, b) <= (a.length >= 7 ? 2 : 1);
  }

  /// Share of the wanted words found (closely) in [have], 0 to 1.
  static double _cover(List<String> want, List<String> have) {
    if (want.isEmpty) return 0;
    var hit = 0;
    for (final w in want) {
      if (have.any((h) => _close(w, h))) hit++;
    }
    return hit / want.length;
  }

  /// 0 to 1: how well [c] matches [q].
  static double score(MediaWanted q, MediaCandidate c) {
    if (q.kind != 'any' && q.kind != c.kind) return 0;
    final want = words(q.title);
    final titleWords = words(c.title ?? '');
    final fileWords = words(c.file ?? '');
    var t = [_cover(want, titleWords), _cover(want, fileWords)].reduce((a, b) => a > b ? a : b);
    // Exact title equality beats a title that only contains the words.
    if (titleWords.isNotEmpty && t == 1 && titleWords.length == want.length) t = 1.1;
    if (q.artist == null) return t / 1.1;
    final artistWant = words(q.artist!);
    final a = [
      _cover(artistWant, words(c.artist ?? '')),
      _cover(artistWant, fileWords),
      _cover(artistWant, words(c.album ?? '')) * 0.5,
      _cover(artistWant, words(c.folder ?? '')) * 0.6,
    ].reduce((x, y) => x > y ? x : y);
    return (t * 0.7 + a * 0.3) / 1.07;
  }

  /// The best matches, best first: one clear winner, several close ones, or none.
  static List<MediaCandidate> rank(MediaWanted q, List<MediaCandidate> all) {
    final scored = [
      for (final c in all)
        if (score(q, c) >= 0.6) (c, score(q, c)),
    ]..sort((x, y) => y.$2.compareTo(x.$2));
    if (scored.isEmpty) return const [];
    final best = scored.first.$2;
    // Same song twice (two copies, a video of it) counts once when everything matches.
    final close = [for (final s in scored) if (best - s.$2 < 0.08) s.$1];
    final seen = <String>{};
    return [for (final c in close) if (seen.add('${norm(c.name)}|${norm(c.artist ?? '')}|${c.kind}')) c];
  }
}
