package com.local.haley.agent;

import java.util.Locale;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Words that act on the result cards over Home: "close my picture", "close this card",
 * "close picture 2", "open the second picture", "bring sound 1 to the front", "make picture 2
 * bigger", "close all the cards". Pure parsing (no Android), so it is checked on its own.
 */
final class HaleyCardWords {
    private HaleyCardWords() {}

    /** What to do. */
    enum Act { CLOSE, OPEN, FRONT, BIGGER, SMALLER, RESET }

    /** Which card: a number counted among its kind (1 = first still open), or one of the marks below. */
    static final int CURRENT = 0, LAST = -1, ALL = -2;

    /** [kind] is null for any card. */
    record Ask(Act act, String kind, int which) {}

    private static final Map<String, Integer> NUMBERS = Map.ofEntries(
            Map.entry("one", 1), Map.entry("first", 1), Map.entry("1st", 1),
            Map.entry("two", 2), Map.entry("second", 2), Map.entry("2nd", 2), Map.entry("to", 2), Map.entry("too", 2),
            Map.entry("three", 3), Map.entry("third", 3), Map.entry("3rd", 3),
            Map.entry("four", 4), Map.entry("fourth", 4), Map.entry("for", 4), Map.entry("4th", 4),
            Map.entry("five", 5), Map.entry("fifth", 5), Map.entry("5th", 5),
            Map.entry("six", 6), Map.entry("sixth", 6), Map.entry("6th", 6),
            Map.entry("seven", 7), Map.entry("seventh", 7), Map.entry("eight", 8), Map.entry("eighth", 8),
            Map.entry("nine", 9), Map.entry("ninth", 9), Map.entry("ten", 10), Map.entry("tenth", 10));

    private static final String KIND = "(cards?|pictures?|photos?|images?|sounds?|songs?|recordings?|code(?: cards?| projects?)?"
            + "|documents?|docs?|queue|results?|details|pop ?ups?|windows?)";
    private static final String NUM = "(\\d{1,2}|one|two|to|too|three|four|for|five|six|seven|eight|nine|ten)";
    private static final String ORD = "(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|1st|2nd|3rd|4th|5th|6th|last|latest|newest|other)";
    private static final String MARK = "(this|that|the|my|current|top|open|all(?: of)?(?: the| my)?|both(?: of)?(?: the| my)?|every)";
    private static final Pattern ASK = Pattern.compile(
            "^(?:please )?(?:can you |could you |would you )?(?:go ahead and )?"
            + "(close|remove|dismiss|hide|get rid of|take away|take off|clear|open|show|expand|enlarge|full screen|bring up|bring|pull up|make|reset|shrink)"
            + "(?: up)?(?: me)? (?:" + MARK + " )?(?:" + MARK + " )?(?:" + ORD + " )?" + KIND
            + "(?: (?:number )?" + NUM + ")?"
            + "(?: card)?"
            + "( to the front| forward| full screen| bigger| larger| smaller| back to (?:its|normal) size| please| for me| now)?$");

    /** The card request in [words] (already plain: lower case, no punctuation), or null. */
    static Ask read(String words) {
        if (words == null) return null;
        String w = words.trim().toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9 ]", " ").replaceAll("\\s+", " ");
        // "Close it", "close that": the card on top.
        if (w.matches("^(?:please )?(?:close|dismiss|hide|remove|get rid of) (?:it|that|this|that one|this one)(?: please)?$"))
            return new Ask(Act.CLOSE, null, CURRENT);
        Matcher m = ASK.matcher(w);
        if (!m.matches()) return null;
        String verb = m.group(1), mark = (m.group(2) == null ? "" : m.group(2)) + " " + (m.group(3) == null ? "" : m.group(3));
        String ord = m.group(4), kindWord = m.group(5), num = m.group(6), tail = m.group(7) == null ? "" : m.group(7).trim();
        boolean plural = kindWord.matches(".*s$") && !kindWord.equals("details") && !kindWord.matches("docs?|.*pop ?ups?");
        boolean all = mark.contains("all") || mark.contains("both") || mark.contains("every") || verb.equals("clear");
        String kind = kind(kindWord);
        int which;
        if (num != null) which = NUMBERS.containsKey(num) ? NUMBERS.get(num) : Integer.parseInt(num);
        else if (ord != null) which = switch (ord) {
            case "last", "latest", "newest" -> LAST;
            case "other" -> CURRENT;
            default -> NUMBERS.get(ord);
        };
        else if (all) which = ALL;
        else if (plural) which = ALL; // "close my pictures": all of them; "show my pictures" is refused below
        else which = CURRENT;
        Act act = switch (verb) {
            case "close", "remove", "dismiss", "hide", "get rid of", "take away", "take off", "clear" -> Act.CLOSE;
            case "open", "show", "expand", "enlarge", "full screen", "bring up", "pull up" -> Act.OPEN;
            case "bring" -> tail.equals("to the front") || tail.equals("forward") ? Act.FRONT : null;
            case "make" -> tail.equals("bigger") || tail.equals("larger") ? Act.BIGGER
                    : tail.equals("smaller") ? Act.SMALLER
                    : tail.startsWith("back to") ? Act.RESET : tail.equals("full screen") ? Act.OPEN : null;
            case "shrink" -> Act.SMALLER;
            case "reset" -> Act.RESET;
            default -> null;
        };
        if (act == null) return null;
        // "Show my pictures" is the picture library, not the cards.
        if (which == ALL && act != Act.CLOSE) return null;
        // "Open my picture" with no number could mean the gallery: only "this/that/current" or a
        // number makes an open about a card. Closing is always about the cards.
        // "Show my last picture" is the newest picture made, not a card (sweep, Dec 8), unless it
        // says card.
        if (act == Act.OPEN && which == LAST && !"card".equals(kindWord) && !w.contains(" card")) return null;
        if (act == Act.OPEN && which == CURRENT && !mark.matches(".*\\b(?:this|that|current|top|open)\\b.*")
                && !"card".equals(kindWord)) return null;
        return new Ask(act, kind, which);
    }

    private static String kind(String word) {
        String k = word.replaceAll("s$", "");
        if (k.startsWith("picture") || k.startsWith("photo") || k.startsWith("image")) return "picture";
        if (k.startsWith("sound") || k.startsWith("song")) return "sound";
        if (k.startsWith("recording")) return "recording";
        if (k.startsWith("code")) return "code";
        if (k.startsWith("doc")) return "document";
        if (k.equals("queue")) return "queue";
        if (k.equals("detail")) return "details";
        return null; // card, result, pop up, window: any card
    }
}
