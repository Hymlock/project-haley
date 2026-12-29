// Features that exist on Haley's screen but cannot run from the wake card (master list,
// "Every feature headless": each item is done when it works from the card). The card opens her screen
// with the request in hand; it never tells the owner to go there and ask again.
import 'haley_interpreter_words.dart';
import 'haley_visible_screen_words.dart';
import 'haley_otp.dart' show HaleyOtp;
import 'sentry_service.dart' show SentryWords;

class HaleyScreenOnly {
  HaleyScreenOnly._();

  static final List<(RegExp, String)> _features = [
    (RegExp(r'\b(?:arm|start|activate|turn on|enable|disarm|stop|turn off)\b.*\bsentry\b|\bsentry (?:mode|protocol)\b'),
        'Sentry mode runs inside Haley.'),
    (RegExp(r'\bmy (?:stocks?|portfolio|crypto|investments?)\b'), 'I do not keep a list of what you own. Ask me for one price, like Apple stock or Bitcoin.'),
    (RegExp(r'\boptical solver\b|\bsolve this (?:equation|problem)\b'),
        'That uses the camera, which Android gives Haley only while her screen is open.'),
    // Found by the emulator walk-through (Dec 9): these said "I can't do that one by voice yet".
    (RegExp(r'^learn this routine$|^watch (?:me|how i)\b'), 'Haley learns a routine by watching her screen with Screen Control on.'),
    (RegExp(r'^save a copy$|^scan this (?:page|document)$|^email this (?:chart|table|document|sheet)\b|^take a photo of this (?:table|chart|page)\b'),
        "That works on a document open on Haley's screen."),
    (RegExp(r'^(?:undo|roll back|go back) (?:the )?(?:last |two |\d+ )?evolves?$|^(?:undo|roll back) (?:my )?personality\b'),
        "Personality versions are in Haley's personality settings."),
    (RegExp(r'^(?:cancel|retry|remove) step \d+$|^dismiss the queue$'), 'Queue steps are changed in the queue: tap View queue.'),
    (RegExp(r'^go to line \w+(?: \w+)?$|^(?:open|show) (?:the )?scratchpad$'), "Code editing is on Haley's Code screen."),
    (RegExp(r'^pairing code \d{6}$'), "The shell pairing code goes in Haley's Permissions screen."),
  ];

  /// These requests need the owner to handle the field in the intended app.
  /// Match only the request, never read notifications or capture field data.
  static String? privateHandoff(String said) {
    final words = said.toLowerCase().trim().replaceFirst(RegExp(r'[.?!]+$'), '')
        .replaceAll(RegExp(r'[ -]+'), ' ').trim();
    if (HaleyOtp.wants(words) ||
        RegExp(r'^(?:please )?(?:read|tell|show|give|copy|say)(?: me)? (?:the |my |that )?'
            r'(?:verification code|sign in code|login code|two factor code|2fa code|otp)'
            r'(?: from (?:the |my )?(?:text|sms|email|message))?$').hasMatch(words)) {
      return 'Use the code in the app or site that asked for it. I don’t read or enter codes from the wake card.';
    }
    return null;
  }

  static bool studioPhotoPicker(String said) => RegExp(
    r'^(?:please )?(?:open (?:the )?studio photo picker|(?:pick|choose|select) (?:a |the )?(?:photo|picture) (?:in|for) (?:pipeline )?studio)[.!?]*$',
    caseSensitive: false,
  ).hasMatch(said.trim());

  static bool wantsVisibleScreenSummary(String said) => isVisibleScreenSummaryRequest(said);
  static const privateQueueLabel = 'Private screen read';
  static const privateQueueNote = 'Ask about the visible screen separately. Private results stay out of the queue.';

  static bool wantsScreenSummary(String said) => wantsVisibleScreenSummary(said) || RegExp(
    r'^(?:(?:hey )?(?:haley|jarvis)[, ]+)?(?:(?:can|could|would) you )?(?:please )?'
    r'(?:summari[sz]e (?:this |the |my |that )?(?:whole |entire |full )?(?:screen|article|page|web ?page|web ?site|site)|what is on my screen|'
    r"tell me (?:about|what is on|what.s on) (?:this|the) (?:article|page|web ?page|web ?site|site)|what(?:'s| is) (?:this|the) (?:article|page|web ?page|web ?site|site) about|give me (?:a |the )?summary of (?:this|the) (?:article|page|web ?page|web ?site|site)|"
    r'read this article|article summary)(?: (?:for me|please))?[.?!]*$',
    caseSensitive: false,
  ).hasMatch(said.trim());

  /// Whether her screen carries [said] out by itself once it is open: the exact Sentry commands,
  /// the live interpreter and the optical solver. The others need something opened or chosen first.
  static bool carriesOn(String said) => SentryWords.askOf(said) != null || HaleyInterpreterWords.ask(said) != null || _carriesOn.hasMatch(said.toLowerCase());
  static final _carriesOn = RegExp(r'\boptical solver\b|\bsolve this (?:equation|problem)\b');

  static final _staysHere = RegExp(r'^(?:I do not|Queue steps)');

  /// What [said] needs her own screen for. [opens]: her screen can do it, so it opens with the request;
  /// [say] is the reason, for a queue step, which never opens a screen.
  static ({String say, bool opens})? find(String said) {
    final t = said.toLowerCase();
    if (HaleyInterpreterWords.ask(said) != null) {
      return (say: 'The live interpreter needs the full screen so both people can see the translation.', opens: true);
    }
    // A question about a feature ("what is sentry mode") is answered elsewhere, not refused.
    if (RegExp(r'^(?:what|who|why|how does|how do|explain|tell me about)\b').hasMatch(t) &&
        !RegExp(r'\bmy (?:stocks?|portfolio)\b').hasMatch(t)) {
      return null;
    }
    if (SentryWords.askOf(said) != null) return (say: 'Sentry mode runs inside Haley.', opens: true); // "guard my phone"
    for (final (re, why) in _features) {
      if (re.hasMatch(t)) return (say: why, opens: !_staysHere.hasMatch(why));
    }
    return null;
  }
}
