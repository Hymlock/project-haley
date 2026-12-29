/// Only a complete owner command starts a routine. Greetings, questions
/// and negated or compound requests do not grant room-control authority.
abstract final class HaleyRoutineWords {
  static final _evening = RegExp(
    r'^(?:please )?(?:run|start|begin|activate|enable|turn on) (?:(?:my|the) )?'
    r'(?:evening|night|bedtime|sleep) (?:routine|protocol)(?: now)?(?: please)?$',
  );

  static String clean(String words) => words.toLowerCase().trim()
      .replaceFirst(RegExp(r'\s*[.!?]+$'), '').replaceAll(RegExp(r'\s+'), ' ');

  static bool startsEvening(String words) => _evening.hasMatch(clean(words));

  static bool eveningGreeting(String words) =>
      const {'good night', 'goodnight', 'time for bed', 'bedtime'}.contains(clean(words));
}