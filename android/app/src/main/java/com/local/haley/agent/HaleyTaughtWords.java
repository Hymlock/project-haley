package com.local.haley.agent;

import java.util.List;
import java.util.Locale;
import java.util.regex.Pattern;

/**
 * Whether words teach or run one of the owner's own saved skills. The card asks this before its
 * quick answers: "record macro battery look" is about a macro, not the battery. Plain Java.
 */
final class HaleyTaughtWords {
    private HaleyTaughtWords() {}

    private static final Pattern TEACH = Pattern.compile(
            "^(?:please )?(?:record (?:a )?(?:new )?macro|teach (?:haley|jarvis)|(?:save|stop|finish|cancel|discard) (?:the |this |that |my )?macro"
            + "|(?:run|replay)(?: my| the)? (?:macro|skill))\\b.*");
    // The same ways of asking as HaleyTaughtSkills.matching (haley_taught_skill.dart).
    private static final String LEAD = "^(?:(?:hey )?haley )?(?:please )?(?:can you |could you |will you )?"
            + "(?:run|replay|do|start|use|play|open|launch|begin|put on|go to|show me|show|give me)(?: me)?(?: my| the)?(?: macro| skill| routine| shortcut)? ";
    private static final String TAIL = "(?: (?:macro|skill|routine))?(?: for me)?(?: please)?(?: now)?$";

    /** @param names the saved names and sayings; "play {item} in vlc" holds a blank for any words */
    static boolean takes(String said, List<String> names) {
        String words = plain(said);
        if (words.isEmpty() || words.length() > 500) return false;
        if (TEACH.matcher(words).matches()) return true;
        String bare = core(words.replaceFirst(LEAD, "")), small = core(bare.replaceFirst(TAIL, ""));
        for (String name : names) {
            String form = core(plain(name));
            // A name that is only a blank would take every request.
            if (form.replaceAll("\\{\\w+\\}", "").isBlank()) continue;
            StringBuilder like = new StringBuilder();
            int at = 0;
            var blank = Pattern.compile("\\{\\w+\\}").matcher(form);
            while (blank.find()) {
                like.append(Pattern.quote(form.substring(at, blank.start()))).append(".+?");
                at = blank.end();
            }
            Pattern whole = Pattern.compile(like + Pattern.quote(form.substring(at)));
            for (String text : List.of(core(words), bare, small)) if (whole.matcher(text).matches()) return true;
        }
        return false;
    }

    private static String core(String s) { return s.replaceFirst("^(?:my|the) ", ""); }

    private static String plain(String s) {
        return s.toLowerCase(Locale.ROOT).replaceAll("['\u2019]", "").replaceAll("[^\\p{L}\\p{M}\\p{N}{}_ ]+", " ").replaceAll(" +", " ").trim();
    }
}
