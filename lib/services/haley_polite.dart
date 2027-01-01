/// The polite words around a command, taken off in one place before a command is matched (review
/// Dec 30, #19: "can you call Mom" worked and "can you please call Mom" or "would you call Mom" did
/// not, because each feature took off one opener its own way). Only the words used to match change;
/// what goes into a message or a note is still the owner's own.
final class HaleyPolite {
  HaleyPolite._();

  /// Any run of openers: "please", "can you please", "would you mind", "I'd like you to", "go ahead and".
  /// "Would you like", "can you be" and the like ask something and stay.
  static final opener = RegExp(
      r"^(?:(?:please|kindly|(?:can|could|would|will) you(?: please)?(?! (?:like|rather|be|have|know|say|think|believe|ever|still)\b)"
      r"|would you mind|do you mind|(?:can|could) i (?:get|have) you to|i(?: would|d|'d) like (?:you )?to|i want you to|i need you to"
      r"|go ahead and|(?:hey |ok |okay )?haley)[\s,]+)+",
      caseSensitive: false);

  /// Polite words at the end: "please", "for me", "thanks", "if you can".
  static final closer = RegExp(
      // Not "haley": "call Haley" may name a contact.
      r"(?:[\s,]+(?:please|for me|thanks|thank you|if you (?:can|could|would|dont mind|don't mind)|would you|will you|could you|can you))+$",
      caseSensitive: false);

  /// [t] without the polite words before and after it; [t] itself when nothing would be left.
  static String strip(String t) {
    final out = t.trim().replaceFirst(opener, '').replaceFirst(closer, '').trim();
    return out.isEmpty ? t.trim() : out;
  }
}
