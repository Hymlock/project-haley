package com.local.haley.agent;

import java.util.regex.Pattern;

/** Whole, live-spoken owner feedback; not a request or a substring match. */
final class HaleyFalseWake {
    /**
     * "False wake" and how the listeners have misheard it on the phone (Dec 20-26: BOSSWAKE,
     * BOASTWAKE, CROSS WAKE, Pass wake, Fast week, False week), only ever as the whole thing said,
     * so "the first week" or "boss" in a sentence is never taken for it.
     */
    private static final String FALSE = "(?:false|falls|boss|boast|bossed|pass|fast|cross)[ -]?(?:wake|week|weak|woke)";

    private static final Pattern UTTERANCE = Pattern.compile(
            "(?:(?:(?:hey|hi|ok|okay)[,]? +)?(?:haley|hailey|hayley|haylee|hailee|halley|hallie)[,.:]? +)?"
            + "(?:(?:that was|it was|that['’]s|it['’]s) +)?(?:a +)?" + FALSE + "(?: +up)?[.!]*",
            Pattern.CASE_INSENSITIVE);

    static boolean matches(String words) { return words != null && UTTERANCE.matcher(words.trim()).matches(); }

    private HaleyFalseWake() {}
}
