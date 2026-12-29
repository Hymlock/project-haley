/// A narrow owner-voice repair for orphaned clauses, not a refusal filter.
/// Standalone yes/no, pronouns, short commands and complete requests pass
/// through unchanged. Typed text is never classified by this rule.
abstract final class HaleyUnclearVoice {
  static const reply = "I didn't catch what you wanted. Could you say that again?";
  static final _orphan = RegExp(
    r"^(?:(?:absolutely|maybe|probably|definitely|possibly)\s+)?be able to (?:detect|recognize|identify|see|hear|tell|find)$"
    r"|^(?:i was going to|i was about to|i wanted to|what i meant was)$",
    caseSensitive: false,
  );
  static bool matches(String words) => _orphan.hasMatch(words.trim()
      .replaceFirst(RegExp(r'[.!?…]+$'), '').trim().replaceAll(RegExp(r'\s+'), ' '));
}
