/// Matches only the active wake phrase at the beginning of an owner-audio
/// transcript. Acoustic detection, echo suppression, and routing belong in
/// the voice pipeline; arbitrary app text must never be passed here.
final class HaleyWakePhrase {
  static const defaultDisplay = 'Haley';
  static final _candidate = RegExp(
    r'^[\p{L}\p{M}\p{N}]+(?: [\p{L}\p{M}\p{N}]+){0,4}$',
    unicode: true,
  );
  static final _word = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
  static final _glue = RegExp(r'^[\s,.;:!?…\-–—]+$', unicode: true);
  static final _leadingGlue = RegExp(r'^[\s,.;:!?…\-–—]+', unicode: true);

  final String display;
  final List<String> _tokens;
  HaleyWakePhrase._(this.display, this._tokens);

  factory HaleyWakePhrase(String phrase) {
    final display = phrase.trim().replaceAll(RegExp(r' +'), ' ');
    if (display.length < 3 ||
        display.length > 40 ||
        !_candidate.hasMatch(display) ||
        !RegExp(r'\p{L}', unicode: true).hasMatch(display)) {
      throw const FormatException('Choose one to five spoken words.');
    }
    return HaleyWakePhrase._(display, display.toLowerCase().split(' '));
  }

  /// null: no wake; empty: wake without a command; nonempty: original command.
  String? extract(String transcript) {
    if (transcript.length > 2048) return null;
    var end = 0;
    var matched = 0;
    for (final token in _word.allMatches(transcript)) {
      final gap = transcript.substring(end, token.start);
      if ((gap.isNotEmpty && !_glue.hasMatch(gap)) ||
          (matched > 0 && gap.isEmpty) ||
          token.group(0)!.toLowerCase() != _tokens[matched]) {
        return null;
      }
      end = token.end;
      matched++;
      if (matched == _tokens.length) {
        final rest = transcript.substring(end);
        if (rest.isEmpty) return '';
        final separator = _leadingGlue.firstMatch(rest);
        if (separator == null) return null;
        return rest.substring(separator.end).trim();
      }
    }
    return null;
  }
}
