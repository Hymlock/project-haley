/// Used only after the normal installed-player route declines. It may open
/// a specific result or the results page, but it never presses a coordinate
/// in a window whose contents it has not verified.
final class HaleyForegroundMedia {
  const HaleyForegroundMedia._(this.query);
  final String query;

  static final _courtesy = RegExp(
    r'^(?:(?:please|can you|could you|will you|would you|i want you to) )+',
    caseSensitive: false,
  );
  static final _play = RegExp(
    r'^play\b(?! (?:the |my |me the )?(?:news|briefing|headlines)\b)',
    caseSensitive: false,
  );
  static final _watch = RegExp(
    r'^watch .+ (?:on|in) youtube\b',
    caseSensitive: false,
  );

  static HaleyForegroundMedia? read(String said) {
    final order = said.trim().replaceFirst(_courtesy, '');
    if (!_play.hasMatch(order) && !_watch.hasMatch(order)) return null;
    final query = order
        .replaceFirst(
          RegExp(r'\s+(?:on|in)\s+youtube\s*[.!?]*$', caseSensitive: false),
          '',
        )
        .replaceFirst(
          RegExp(
            r'^(?:play(?:\s+(?:(?:the|a)\s+)?song|\s+music)?|watch)\s*',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    const generic = {
      '',
      'a song',
      'song',
      'music',
      'some music',
      'songs',
      'the song',
      'the music',
    };
    return HaleyForegroundMedia._(
      generic.contains(query.toLowerCase()) ? 'popular hit songs' : query,
    );
  }

  Future<({String spoken, bool opened})> answer({
    required bool Function() onlineAllowed,
    required bool Function() stillActive,
    required Future<String?> Function(String query) findVideo,
    required Future<bool> Function(Uri url) open,
  }) async {
    if (!onlineAllowed()) {
      return (
        spoken:
            'No installed player took that request. Online features are off.',
        opened: false,
      );
    }
    if (!stillActive())
      return (spoken: 'Playback was not started.', opened: false);
    final found = await findVideo(query);
    if (!stillActive() || !onlineAllowed()) {
      return (spoken: 'Playback was not started.', opened: false);
    }
    final exact =
        found != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(found);
    final uri = exact
        ? Uri.https('www.youtube.com', '/watch', {'v': found})
        : Uri.https('www.youtube.com', '/results', {'search_query': query});
    try {
      final opened = await open(uri);
      if (opened) {
        return (
          spoken: exact
              ? 'I asked YouTube to open the result.'
              : 'I opened the YouTube results. Choose the one you want to play.',
          opened: true,
        );
      }
    } on Object {
      // Failed or unknown: don't open a second thing or claim playback.
    }
    return (spoken: 'I could not verify that YouTube opened.', opened: false);
  }
}
