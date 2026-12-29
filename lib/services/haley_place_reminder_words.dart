/// Only explicit owner-local place conditions. Task words such as "at 7 pm"
/// remain part of the task, not an instruction to Android Clock.
final class HaleyPlaceReminderWords {
  const HaleyPlaceReminderWords(this.place, this.task);
  final String place;
  final String task;

  static const _movement = r'(?:get(?: back)?(?: to)?|arrive(?: at| in)?|come(?: back)?(?: to)?|reach)';
  static const _condition = r'when i ' + _movement + r' (?!to\b|at\b|in\b)';
  static const _lead = r'^(?:(?:hey )?ha(?:ley|iley|yley)[,! ]+)?(?:please )?(?:remind me|(?:set|make|create|add)(?: me)? an? reminder)\s+';
  static final _front = RegExp(_lead + _condition + r'(.{1,80}?)[, ]+(?:to|about) (.{1,280})$', caseSensitive: false);
  static final _back = RegExp(_lead + r'(?:to|about) (.{1,280}?)[, ]+' + _condition + r'(.{1,80})$', caseSensitive: false);
  static final _hasPlace = RegExp(_lead + r'.*?when i (?:get|arrive|come|reach)\b', caseSensitive: false);

  static String _clean(String text) => text.trim().replaceAll(RegExp(r'\s+'), ' ');
  static String _place(String words) => words.trim().replaceFirst(RegExp(r'^(?:my|the) ', caseSensitive: false), '')
      .replaceFirst(RegExp(r'[.!?]+$'), '').trim();

  /// Even malformed place reminders must not fall back to a timed alarm.
  static bool containsPlaceCondition(String text) => _hasPlace.hasMatch(_clean(text));

  static HaleyPlaceReminderWords? parse(String text) {
    final line = _clean(text);
    final match = _front.firstMatch(line);
    final back = match == null ? _back.firstMatch(line) : null;
    if (match == null && back == null) return null;
    final place = _place((match ?? back)![match == null ? 2 : 1]!);
    final task = (match ?? back)![match == null ? 1 : 2]!.trim();
    if (place.isEmpty || task.isEmpty) return null;
    return HaleyPlaceReminderWords(place, task);
  }
}
