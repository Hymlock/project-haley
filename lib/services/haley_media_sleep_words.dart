// Keep the skill book, clock disambiguation, and actual media action on the
// same exact grammar. These words never request a regular Android timer.
final _cancel = RegExp(r'^(?:cancel|clear|turn off) (?:the |my )?(?:media )?sleep timer$');
final _set = RegExp(
  r'^(?:(?:(?:set|start) )?(?:a |the |my )?(?:media )?sleep timer (?:for|in) (.+)|'
  r'(?:stop playing|(?:stop|pause) (?:the )?(?:music|playback)) in (.+ (?:seconds?|secs?|minutes?|mins?|hours?|hrs?)))$',
);

({bool cancel, String? duration})? parseHaleyMediaSleep(String words) {
  final t = words.toLowerCase()
      .replaceAll(RegExp(r"[’']"), '')
      .replaceAll(RegExp(r'[?!.,]+'), '')
      .replaceFirst(RegExp(r'^(?:hey\s+)?haley[\s,]+'), '')
      .replaceFirst(RegExp(r'^(?:please|can you|could you)\s+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (t.length > 120) return null;
  if (_cancel.hasMatch(t)) return (cancel: true, duration: null);
  final match = _set.firstMatch(t);
  return match == null ? null : (cancel: false, duration: match[1] ?? match[2]);
}