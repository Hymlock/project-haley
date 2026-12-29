// Model-written words are not a tool result. Keep the existing claim guard
// shared by app chat, Home fallback and model-written lookup replies.
import 'haley_fact_fallback.dart';

class HaleyReplyClaims {
  static final RegExp _actionClaim = RegExp(
    r"(?:\bi(?:'ve| have| just|'ll| will|'m| am) (?:just |now |already |successfully )*(?:open|clos|launch|start|play|paus|generat|creat|mak|made|sav|sen[dt]|add|set|turn|switch|delet|mov|chang|updat|schedul|call|text|download|install|stor)(?:e|ed|ing|s)?\b"
    // ...but not talk about the answer itself: "I made a mistake", "I just made that up",
    // "I've started thinking", "I have created a short list for you: ...".
    r"(?! (?:up|that up|it up|a mistake|an error|progress|sense|you (?:a lot|some|time|plenty)|thinking|to think|wondering|"
    r"(?:a|an|this|that) (?:short |quick |simple |little |brief |small )?(?:list|poem|summary|plan|draft|story|outline|table|note|example|joke|haiku|song for you:)))"
    // A sentence that opens with an action word and is about it ("Playing guitar takes practice",
    // "Turning 30 is a milestone") is not a claim; "Playing your workout mix now." is.
    r"|(?:^|[.!?] )(?:opening|playing|starting|launching|generating|creating|saving|sending|closing|turning|setting)\b"
    r"(?![^.!?]*\b(?:is|are|was|were|takes|took|helps|usually|costs|cost|requires|needs|can|could|makes|means|gets|seems|should|tends)\b)"
    r"|\bi sent (?:the|your|that) (?:message|text|email)\b"
    r"|\b(?:has been|have been|is now|are now) (?:open|opened|playing|closed|saved|generated|created|added|sent|set)\b"
    r"|\benjoy your (?:music|song|playlist|mix|show|video|movie|podcast|audiobook|station|tunes|picture|photo|image)\b)",
    caseSensitive: false,
  );

  /// A reply that itself says it cannot do something is already honest.
  static final RegExp _saysCannot = RegExp(
    r"\bi (?:can't|cannot|can not|am not able to|'m not able to|am unable to|'m unable to|don't have a way to)\b",
    caseSensitive: false,
  );

  /// "Your flashlight is now on": a state the chat model cannot have caused or checked (the
  /// same rule as the wake panel's STATE_CLAIM, so every path answers alike).
  static final RegExp _stateClaim = RegExp(
    r"\b(?:is|are|has been|have been|it's|its|they're) (?:now |all |already |successfully )+"
    r"(?:on|off|open|opened|closed|playing|paused|set|enabled|disabled|activated|deactivated|sent|saved|"
    r"running|started|stopped|connected|muted|locked|unlocked|done|ready for you)\b(?! (?:to|from|until|when|once|of)\b)"
    r"|\b(?:flashlight|torch|light|wi-?fi|bluetooth|alarm|timer|music|volume|brightness|camera|reminder) "
    r"(?:is|has been) (?:now |turned |switched |set )*(?:on|off|set|up|down|playing|open)\b(?! (?:a|an|the|in|at|my|your) )"
    // Terse confirmations and promises: "Okay, flashlight on.", "Got it, calling Mom.",
    // "I'll remind you at 5.", "The alarm will ring at 7."
    r"|^\W*(?:(?:ok(?:ay)?|alright|sure|got it|done|you got it)\W+)?(?:flashlight|torch|lights?|wi-?fi|bluetooth|volume|brightness|music|do not disturb|dnd) (?:on|off|up|down)\W*$"
    r"|^\W*(?:ok(?:ay)?|alright|sure|got it|done|you got it)\W+(?:calling|texting|messaging|dialing|opening|playing|starting|turning|setting|sending)\b"
    r"|\bi(?:'ll| will) (?:remind|wake|alert|notify|ping|call|text|message) you\b"
    r"|\b(?:alarm|timer|reminder) (?:will|is going to) (?:ring|go off|sound|remind)\b",
    caseSensitive: false,
  );

  /// Only a tool result may say that something was done. The chat model has no tools, so a
  /// chat reply that claims an action ("I've opened...", "added to your library") is replaced.
  /// A long answer is judged by how it opens: a story may well say "I opened the door". What it
  /// claims to have done in its last words is left out.
  static String filter(String reply, {String question = ''}) {
    // A speaker label the small model writes before its answer ("Haley: Thank you…", seen on
    // the phone Dec 15) is never part of what she says.
    reply = reply.replaceFirst(RegExp(r'^\s*(?:haley|assistant|jarvis)\s*:\s*', caseSensitive: false), '');
    if (reply.length > 600) {
      final opens = reply.substring(0, 240);
      final said = _judge(opens, question);
      if (said != opens) return said;
      final last = reply.lastIndexOf(RegExp(r'(?<=[.!?])\s+'), reply.length - 2);
      if (last > 240 && _judge(reply.substring(last).trim(), '') != reply.substring(last).trim()) return reply.substring(0, last).trimRight();
      return reply;
    }
    return _judge(reply, question);
  }

  static String _judge(String reply, String question) {
    if (HaleyFactFallback.unavailable(question) != null ||
        (_deviceAsked.hasMatch(question) && _figure.hasMatch(reply)) ||
        _personalReading.hasMatch(reply)) {
      return 'I could not read that from the phone, so I will not guess.';
    }
    // "Let me check that for you": the chat model has nothing to check with, so a promise
    // to go and look is never kept (owner, Dec 6: "but then nothing ever happened").
    if (reply.length < 220 &&
        _emptyPromise.hasMatch(reply) &&
        !_saysCannot.hasMatch(reply)) {
      return 'I do not have a way to look that up, so I will not pretend to.';
    }
    return !_saysCannot.hasMatch(reply) &&
            (_actionClaim.hasMatch(reply) || _stateClaim.hasMatch(reply))
        ? 'I could not do that. Nothing was changed.'
        : reply;
  }

  static final RegExp _emptyPromise = RegExp(
    r"\b(?:let me|allow me to|i'll|i will|i am going to|i'm going to|i can|i'm|i am)(?: just| quickly| go| go and| now)* "
    r"(?:check|checking|look|looking|find|finding|search|searching|pull|pulling|fetch|fetching|locate|locating|grab|grabbing|see what|get that|getting that)\b"
    r"|\b(?:one moment|just a moment|give me a (?:moment|second|sec|minute)|hold on|hang on|bear with me)\b",
    caseSensitive: false,
  );

  /// A question about the phone itself, and a figure in the reply: only a real reading
  /// (a tool result) may give one. The chat model cannot know it.
  static final RegExp _deviceAsked = RegExp(
    r"\b(?:storage|space|disk|battery|charge|charged|charging|memory|ram|wi-?fi|signal|data usage|screen time|(?:phone|device|battery) temperature|cpu|media volume|volume level|battery health|compass|sensor readings|gigabytes?|megabytes?)\b",
    caseSensitive: false,
  );
  static final RegExp _figure = RegExp(
    r"\b\d[\d.,]*\s?(?:gb|gigabytes?|mb|megabytes?|tb|terabytes?|percent|%|mah|hours?|minutes?|degrees?|dbm?|m[av]|watts?)",
    caseSensitive: false,
  );

  // Explicit claims about this user's device are not generic operating advice.
  static final RegExp _personalReading = RegExp(
    r"\byour (?:phone|device|battery|(?:media )?volume|wi-?fi|network|internet connection|sensor|storage) "
    r"(?:is|reads|reports|has|shows) (?:at |currently |now |about |roughly |around |not |fully |still )*"
    r"(?:\d|charging\b|discharging\b|connected\b|disconnected\b|online\b|offline\b|muted\b|unmuted\b)",
    caseSensitive: false,
  );
}
