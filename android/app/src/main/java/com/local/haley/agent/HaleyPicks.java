package com.local.haley.agent;

import java.util.List;
import java.util.Locale;

/** Whether words answer the "which one?" on the card, so nothing else takes them first. Plain Java. */
final class HaleyPicks {
    private HaleyPicks() {}

    private static final String WHICH = "(?:the )?(?:number )?(?:first|second|third|fourth|fifth|sixth|last|one|two|three|four|five|six|[1-6])(?: one)?"
            + "|yes|yeah|yep|yup|sure|correct|right|that one|thats (?:it|the one)|ok|okay|yes please"
            + "|no|nope|neither|none|none of them|neither of them|cancel|never ?mind|forget it|no thanks"
            // "Yes, and don't ask again" (HaleyReply.always on the Dart side).
            + "|always(?: (?:do|allow))?(?: (?:it|that|this))?|(?:yes|yeah|yep|yup|sure|ok|okay|do it|go ahead) (?:and )?(?:dont|do not|never|stop) (?:ask|asking)(?: me)?(?: again| next time| anymore| any more)?";

    /** Anything else goes its usual way; a name heard differently is still matched by sound there. */
    static boolean takes(String said, List<String> choices) {
        if (choices == null || choices.isEmpty() || said == null) return false;
        String t = plain(said).replaceFirst("^(?:um |uh |oh )", "");
        if (t.isEmpty()) return false;
        if (t.matches(WHICH)) return true;
        String rest = t.replaceFirst("^(?:(?:yes|yeah|no|i meant|i mean|use|open|the|its|always|remember) )+", "")
                .replaceFirst(" (?:one|please|always|from now on|every time|(?:and )?remember (?:it|that|this))$", "");
        String digits = t.matches("(?:the )?(?:one )?(?:ending )?(?:in |with )?[0-9 ]+") ? t.replaceAll("[^0-9]", "") : "";
        for (String one : choices) {
            if (digits.length() > 1 && one.replaceAll("[^0-9]", "").endsWith(digits)) return true;
            String name = plain(one);
            if (name.equals(rest) || rest.length() > 2 && (" " + name + " ").contains(" " + rest + " ")) return true;
            if (rest.startsWith(name + " ") && rest.split(" ").length <= name.split(" ").length + 2) return true;
        }
        return false;
    }

    private static String plain(String s) {
        return s.toLowerCase(Locale.ROOT).replaceAll("['\u2019]", "").replaceAll("[^\\p{L}\\p{N}]+", " ").trim();
    }
}
