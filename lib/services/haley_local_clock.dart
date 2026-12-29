/// The phone's own local clock. The two old grammars are kept as an explicit
/// union: a local alias added on one surface should work on the other too.
/// Neither grammar accepts business hours, future events, or another time zone.
abstract final class HaleyLocalClock {
  static final _screen = RegExp(
    r"^(?:(?:hey |ok |okay )?(?:haley|jarvis)[, ]+)?(?:(?:can|could) you )?(?:please )?(?:tell me )?(?:"
    r"what time is it|what(?:'s| is) the (?:current |local )?(?:time|date|day)|what(?:'s| is) the time and date|"
    r"(?:the )?(?:current|local) (?:time|date)|what(?:'s| is) (?:today's|todays) date|what(?:'s| is) the date today|"
    r"what day is (?:it|today)|what day of the week is it|what(?:'s| is) today|do you (?:have|know) the time|"
    r"the time|the date|time|date)(?: is it| is)?(?: (?:right now|now|today|please|here))*$",
  );
  static final _card = RegExp(
    r"^(?:(?:hey |ok |okay )?(?:haley|jarvis)[, ]+)?(?:what(?:'s| is)? (?:the )?(?:time|date|day)(?: is it)?(?: (?:now|right now|today))?"
    r"|what time is it(?: now| right now)?|what day is (?:it|today)|what(?:'s| is) today(?:'s date)?|time|date|tell me the time)[?.!]*$",
    caseSensitive: false,
  );

  // Courtesy applies only to the exact local clock grammars below. Nothing
  // strips it out of a different request or a real conversation follow-up.
  static final _courtesy = RegExp(
    r'^(?:(?:hey |ok |okay )?(?:haley|jarvis)[, ]+)?(?:thanks|thank you)[, ]+',
    caseSensitive: false,
  );

  static String _clockInput(String said) =>
      said.trim().replaceFirst(_courtesy, '').trim();

  static bool wants(String said) {
    final text = _clockInput(said);
    return _card.hasMatch(text) ||
        _screen.hasMatch(text.toLowerCase().replaceAll(RegExp(r'[?.!,]+$'), '').trim());
  }

  static String reply(String said, String Function(String) clockFor) =>
      'It is ${clockFor(_clockInput(said))}.';
}
