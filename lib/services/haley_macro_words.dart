/// Shared demonstration-save utterances. A command that names video or
/// audio is not a demonstration save.
abstract final class HaleyMacroWords {
  static const _lead =
      r"(?:(?:ok(?:ay)?|alright|all right|hey haley|haley|please)[, ]+)*";
  static final _saveMacro = RegExp(
    "^$_lead"
    r"(?:save(?: (?:the |this |that |my )?(?:macro|skill|recording|that|it|this))?|(?:stop|finish|end)(?: (?:the )?(?:recording|watching|macro))?|(?:finished|done)(?: (?:recording|watching))?|all done|i(?:'m| am) (?:done|finished)|that(?:'s| is|s) (?:it|all))(?: now| please)?[.!]*$",
    caseSensitive: false,
  );

  static bool saves(String words) => _saveMacro.hasMatch(words.trim());
}
