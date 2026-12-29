/// Explicit owner requests for offline audio generation, parsed from the
/// owner's own transcript only. Mirrors
/// HaleyImageVoiceIntent: never parse OCR, app, or model text, and a
/// compound request ("... and then send it") is NOT an audio intent.
sealed class HaleyAudioVoiceIntent {
  const HaleyAudioVoiceIntent();

  static final RegExp _request = RegExp(
    r"^(?:(?:can|could|would|will) you |please )*"
    r"(?:(?:generate|make|create|give|get|do|produce)(?: me| us)?|(?:i (?:want|need)|i'd like|i would like|let me see|let's see|how about)(?: to (?:see|have|get))?) "
    r"(?:(?:an? |the |another )?(?:short |quick |little )?(?:audio(?: clip)?|sound(?: effect)?|clip|noise) (?:of|like) )(.+)$"
    // "Give me five seconds of ocean waves", "make 8 seconds of rain".
    r"|^(?:(?:can|could|would|will) you |please )*(?:generate|make|create|give|get|produce)(?: me| us)? (\d{1,2}|two|three|four|five|six|seven|eight|nine|ten|eleven) seconds? of (.+)$"
    // "Make a door knock sound effect", "play a rain sound", "play me some thunder noise".
    r"|^(?:(?:can|could|would|will) you |please )*(?:generate|make|create|give|get|produce|play)(?: me| us)? (?:an? |the |some )(.+?) (?:sound effects?|sounds?|noises?)$",
    caseSensitive: false,
  );
  static final RegExp _seconds = RegExp(
    r'^(.*?) (?:for )?(\d{1,2}) seconds?$',
    caseSensitive: false,
  );
  static final RegExp _controls = RegExp(r'[\x00-\x1F\x7F\u202A-\u202E\u2066-\u2069]');
  static final RegExp _separateAction = RegExp(
    r'\b(?:and then|then|and) (?:send|share|email|upload|delete|move|rename|open|save|play)\b',
    caseSensitive: false,
  );

  static final RegExp _list = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:list|show) (?:me )?'
    r'(?:the |my |all )?(?:generated (?:audio|clips|sounds)|(?:audio|clips|sounds) (?:we|I|you|Haley) (?:have )?generated)$',
    caseSensitive: false,
  );
  static final RegExp _recent = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:show|open) (?:me )?'
    r'(?:the |my |that )?(?:last|latest|most recent|previous) '
    r'(?:generated )?(?:audio|clip|sound)(?: we generated)?$',
    caseSensitive: false,
  );
  static final RegExp _numbered = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:show|open) (?:me )?'
    r'(?:generated )?(?:audio|clip|sound) (?:number )?([1-9]|1[0-9]|20)$',
    caseSensitive: false,
  );
  static final RegExp _named = RegExp(
    r'^(?:(?:can|could|would) you |please )?(?:show|open) (?:me )?'
    r'(?:the |my )?(?:generated )?(?:audio|clip|sound) (?:called|named|about) (.+)$',
    caseSensitive: false,
  );

  static HaleyAudioVoiceIntent? fromOwnerTranscript(String speech) {
    if (speech.length > 520 || _controls.hasMatch(speech)) return null;
    var text = speech.trim().replaceAll(RegExp(r' +'), ' ');
    text = text.replaceFirst(RegExp(r'(?:,? please)?[.!?]*$', caseSensitive: false), '').trim();
    if (_list.hasMatch(text)) return const ListGeneratedAudio();
    if (_recent.hasMatch(text)) return const ShowLatestGeneratedAudio();
    final numbered = _numbered.firstMatch(text);
    if (numbered != null) return ShowNumberedGeneratedAudio(int.parse(numbered[1]!));
    final named = _named.firstMatch(text);
    if (named != null) {
      final label = named[1]!.trim();
      if (label.isEmpty || label.length > 96 || _separateAction.hasMatch(label)) return null;
      return ShowNamedGeneratedAudio(label);
    }
    final song = parseSong(text);
    if (song != null) return song;
    final request = _request.firstMatch(text);
    if (request == null) return null;
    var description = (request[1] ?? request[3] ?? request[4] ?? '').trim();
    var seconds = 4;
    if (request[2] != null) {
      const words = {'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10, 'eleven': 11};
      final n = int.tryParse(request[2]!) ?? words[request[2]!.toLowerCase()]!;
      if (n < 2 || n > 11) return null; // out of engine range: not ours to guess
      seconds = n;
    }
    final withSeconds = _seconds.firstMatch(description);
    if (withSeconds != null) {
      final parsed = int.parse(withSeconds[2]!);
      if (parsed < 2 || parsed > 11) return null; // out of engine range: not ours to guess
      description = withSeconds[1]!.trim();
      seconds = parsed;
    }
    if (description.isEmpty || description.length > 400 || _separateAction.hasMatch(description)) {
      return null;
    }
    return GenerateLocalAudio(description, seconds: seconds);
  }
}

// ---------------------------------------------------------------- songs
// Songs with sung words or longer music (ACE-Step 1.5 on the phone):
// "sing me a song about my cat", "make a two minute country song about
// trucks", "make a lo-fi beat", "make a song with the words: ...".

final RegExp _songStart = RegExp(
  r"^(?:(?:hey |ok |okay )?(?:haley|hailey|hayley),? )?(?:(?:can|could|would) you |please |i want you to |i'd like you to )?"
  r'(make|create|generate|compose|produce|sing|record|write and sing|write and record|write)(?: me| us)?\b ?(.*)$',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _songWord = RegExp(
    r'\b(?:songs?|tunes?|tracks?|beats?|jingles?|instrumentals?|music|melod(?:y|ies)|ballads?|raps?|lullab(?:y|ies)|anthems?|soundtracks?|(?:piano|guitar|violin|orchestral|musical) pieces?)\b',
    caseSensitive: false);
final RegExp _sungWord = RegExp(
    r'\b(?:sung|singing|vocals?|lyrics|with (?:a )?voice|with words)\b',
    caseSensitive: false);
final RegExp _noVocals = RegExp(
    r',? ?\b(?:instrumental(?: only)?|(?:with )?no (?:vocals|singing|words|lyrics)|nothing with (?:vocals|singing|words|lyrics)|without (?:any )?(?:vocals|singing|words|lyrics))\b',
    caseSensitive: false);
final RegExp _lyricsPart = RegExp(
    r'[,.]? (?:with|using|to) (?:the |these |my )?(?:words|lyrics)(?: of)?[:,]? (.+)$',
    caseSensitive: false, dotAll: true);
final RegExp _notSong = RegExp(
    r'\b(?:playlist|sound effect|audio clip|ringtone of|sound of|clip of)\b|^(?:a |the )?(?:list|note|text|message)\b',
    caseSensitive: false);
const _numberWords = {
  'a': 1, 'an': 1, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'ten': 10,
  'fifteen': 15, 'twenty': 20, 'thirty': 30, 'forty': 40, 'forty five': 45, 'forty-five': 45,
  'fifty': 50, 'sixty': 60, 'ninety': 90, 'half a': 0,
};
final RegExp _songLength = RegExp(
    r'\b(?:for |about |around )?(\d{1,3}|forty[ -]five|half a|an?|one|two|three|four|five|six|ten|fifteen|twenty|thirty|forty|fifty|sixty|ninety)[ -](second|minute)s?(?: long)?\b',
    caseSensitive: false);

/// A song request, or null. The engine takes 10 seconds to 4 minutes.
GenerateLocalSong? parseSong(String text) {
  final m = _songStart.firstMatch(text.trim());
  if (m == null) return null;
  final verbSing = const {'sing', 'write and sing'}.contains(m.group(1)!.toLowerCase());
  var rest = m.group(2)!.trim();
  if (rest.isEmpty && !verbSing) return null;
  if (!_songWord.hasMatch(rest) && !verbSing) return null;
  // "Write me a little jazzy song" is a song; "write a report on song birds" is a document.
  if (m.group(1)!.toLowerCase() == 'write' &&
      !RegExp(r'^(?:an? |some |the )?(?:[\w-]+,? ){0,3}(?:songs?|tunes?|jingles?|ballads?|raps?|lullab(?:y|ies)|anthems?|melod(?:y|ies)|beats?)(?=$|,| (?:about|for|with|that|to|of|in|on|and|nothing|without|but)\b)',
              caseSensitive: false)
          .hasMatch(rest)) {
    return null;
  }
  if (_notSong.hasMatch(rest)) return null;
  var lyrics = '';
  final lp = _lyricsPart.firstMatch(rest);
  if (lp != null) {
    lyrics = lp.group(1)!.trim();
    rest = rest.substring(0, lp.start).trim();
  }
  if (RegExp(r'\b(?:and then|then|and) (?:send|share|email|upload|delete|move|rename|post)\b', caseSensitive: false)
      .hasMatch(rest)) {
    return null;
  }
  var seconds = 60;
  var asked = 0;
  final len = _songLength.firstMatch(rest);
  if (len != null) {
    final raw = len.group(1)!.toLowerCase();
    final n = int.tryParse(raw) ?? _numberWords[raw.replaceAll('-', ' ')] ?? _numberWords[raw] ?? 1;
    asked = len.group(2)!.toLowerCase() == 'minute' ? (raw == 'half a' ? 30 : n * 60) : n;
    seconds = asked.clamp(GenerateLocalSong.minSeconds, GenerateLocalSong.maxSeconds);
    rest = (rest.substring(0, len.start) + rest.substring(len.end)).replaceAll(RegExp(r'\s+'), ' ').trim();
  }
  final instrumental = _noVocals.hasMatch(rest) ||
      (lyrics.isEmpty && !verbSing && !_sungWord.hasMatch(rest));
  rest = rest.replaceAll(_noVocals, '').replaceAll(RegExp(r'\s+'), ' ').trim();
  rest = rest.replaceFirst(RegExp(r'^(?:of|for) ', caseSensitive: false), '');
  var caption = rest.isEmpty ? 'a song' : rest;
  if (caption.length > 400) return null;
  if (lyrics.length > 4000) lyrics = lyrics.substring(0, 4000);
  return GenerateLocalSong(caption,
      lyrics: instrumental ? '[Instrumental]' : lyrics,
      seconds: seconds,
      askedSeconds: asked);
}

final class GenerateLocalSong extends HaleyAudioVoiceIntent {
  const GenerateLocalSong(this.caption, {this.lyrics = '', this.seconds = 60, this.askedSeconds = 0});
  static const minSeconds = 10, maxSeconds = 240;

  /// The style and subject, in the owner's words.
  final String caption;

  /// Words to sing; empty lets the song planner write them; "[Instrumental]" means no singing.
  final String lyrics;
  final int seconds;

  /// The length the owner asked for, when it was outside the engine's range (0 if none was given).
  final int askedSeconds;

  bool get instrumental => lyrics == '[Instrumental]';
}

final class GenerateLocalAudio extends HaleyAudioVoiceIntent {
  const GenerateLocalAudio(this.description, {this.seconds = 4});
  final String description;

  /// Engine range is 2-11 seconds (LocalAudio); the parser enforces it.
  final int seconds;
}

final class ListGeneratedAudio extends HaleyAudioVoiceIntent {
  const ListGeneratedAudio();
}

final class ShowLatestGeneratedAudio extends HaleyAudioVoiceIntent {
  const ShowLatestGeneratedAudio();
}

final class ShowNumberedGeneratedAudio extends HaleyAudioVoiceIntent {
  const ShowNumberedGeneratedAudio(this.number);
  final int number;
}

final class ShowNamedGeneratedAudio extends HaleyAudioVoiceIntent {
  const ShowNamedGeneratedAudio(this.label);
  final String label;
}
