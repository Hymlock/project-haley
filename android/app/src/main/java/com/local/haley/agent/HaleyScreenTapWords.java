package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** "Tap Send", "open the second link", "click the one that says total": one press, asked for outright. */
final class HaleyScreenTapWords {
    /**
     * @param name what it is called, or "" for "the second link"
     * @param kind link, button, box, item, or "" when the owner did not say
     * @param which 1 = first, -1 = last, 0 = not said
     * @param sure the words can only mean the screen; otherwise, when nothing there fits, they are about something else
     * @param within a label that only has the name somewhere inside it counts ("press" and "hit" are everyday
     *               words: "hit play" wants a Play button, not any label with play in it)
     */
    record Ask(String name, String kind, int which, boolean sure, boolean within) {}

    private static final String ORDINAL =
            "first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last|top|bottom|1st|2nd|3rd|4th|5th|6th|7th|8th|9th|10th";
    private static final List<String> ORDER = List.of("first", "second", "third", "fourth", "fifth", "sixth", "seventh",
            "eighth", "ninth", "tenth");
    private static final List<String> NUMBERS = List.of("zero", "one", "two", "three", "four", "five", "six", "seven",
            "eight", "nine", "ten");
    private static final String KIND =
            "links?|buttons?|tabs?|icons?|box|text box|field|bar|results?|items?|rows?|lines?|options?|videos?|photos?|pictures?|pics?|images?|entry|one|checkbox|switch";
    private static final Pattern VERB = Pattern.compile("^(tap|click|press|touch|hit|select|choose|pick|open)(?: on)? (.+)$");
    private static final Pattern PLACE = Pattern.compile("^(?:the )?(" + ORDINAL + ")(?: (.+))?$");
    private static final Pattern SAYS = Pattern.compile("^(?:the )?(?:(" + KIND + ") )?(?:that says|that reads|called|named|labeled|labelled|marked) (.+)$");
    private static final Pattern NAMED = Pattern.compile("^(?:the |a )?(.+?)(?: (" + KIND + "))?$");

    static Ask parse(String raw) {
        if (raw == null || raw.length() > 140) return null;
        String text = raw.trim().toLowerCase(Locale.ROOT).replace('’', '\'').replaceAll("[.!?]+$", "").replaceAll("\\s+", " ")
                .replaceFirst("^(?:(?:hey )?haley[ ,]+|please |can you |could you |now |and )+", "")
                .replaceFirst("(?:,? please| for me| on (?:the|my|this) (?:screen|page))+$", "");
        Matcher verb = VERB.matcher(text);
        if (!verb.matches()) return null;
        boolean sure = verb.group(1).matches("tap|click");
        boolean tapping = sure || verb.group(1).matches("press|touch|hit");
        String rest = verb.group(2);
        // "Press and hold" is another thing, and "it" names nothing on the screen.
        if (rest.matches("(?:and|it|that|this|here|there|me|the screen|anywhere)\\b.*")) return null;
        Matcher says = SAYS.matcher(rest);
        if (says.matches()) return new Ask(says.group(2), kind(says.group(1)), 0, tapping, true);
        Matcher place = PLACE.matcher(rest);
        // "Top up" and "top stories" are names; "the top photo" is a place.
        boolean called = place.matches() && place.group(2) != null && place.group(1).matches("top|bottom") && !place.group(2).matches(KIND);
        if (place.matches() && !called) {
            String what = place.group(2) == null ? "" : place.group(2);
            // "Open the first photo" is her own photo cards; "select the top photo" is the one in sight.
            if (kind(what).equals("photo") && verb.group(1).equals("open")) return null;
            // "Select the top" and "press the bottom" name no thing to press.
            if (what.isEmpty() && place.group(1).matches("top|bottom")) return null;
            if (what.matches(KIND)) return new Ask("", kind(what), order(place.group(1)), sure, true);
            // "Open the first email" may be about her own things; a plain verb for pressing is not.
            if (!tapping) return null;
            Matcher named = NAMED.matcher(what);
            return what.isEmpty() || !named.matches() ? new Ask("", "item", order(place.group(1)), sure, true)
                    : new Ask(named.group(1), kind(named.group(2)), order(place.group(1)), sure, sure);
        }
        // "Select" and "open" with a plain name belong to apps, files and cards.
        if (!tapping) return null;
        Matcher named = NAMED.matcher(rest);
        return named.matches() ? new Ask(named.group(1), kind(named.group(2)), 0, sure, sure) : null;
    }

    /** An answer to "Which one?" among {@code labels}, as the same request with the place filled in. */
    static Ask pick(String said, Ask open, List<String> labels) {
        String whole = plain(said);
        for (int i = 0; i < labels.size(); i++)
            if (whole.equals(plain(labels.get(i)))) return new Ask(open.name(), open.kind(), i + 1, true, true);
        String text = whole.replaceFirst("^(?:(?:the|tap|click|press) )+", "").replaceFirst("(?: one| please)+$", "");
        if (text.matches(ORDINAL)) return new Ask(open.name(), open.kind(), order(text), true, true);
        String count = text.replaceFirst("^number ", "");
        int at = NUMBERS.indexOf(count);
        if (at < 0 && count.matches("\\d")) at = Integer.parseInt(count);
        if (at > 0) return at <= labels.size() ? new Ask(open.name(), open.kind(), at, true, true) : null;
        if (text.isEmpty()) return null;
        int found = 0;
        for (int i = 0; i < labels.size(); i++) {
            if (fits(labels.get(i), new Ask(text, "", 0, true, true)) == 0) continue;
            if (found != 0) return null;
            found = i + 1;
        }
        return found == 0 ? null : new Ask(open.name(), open.kind(), found, true, true);
    }

    private static String kind(String said) {
        if (said == null || said.equals("one")) return said == null ? "" : "item";
        if (said.startsWith("link")) return "link";
        if (said.startsWith("button")) return "button";
        if (said.matches("box|text box|field|bar")) return "box";
        if (said.matches("(?:photo|picture|pic|image)s?")) return "photo";
        return said.matches("(?:result|item|row|line|option|video)s?|entry") ? "item" : "";
    }

    private static int order(String said) {
        if (said.matches("last|bottom")) return -1;
        if (said.equals("top")) return 1;
        int at = ORDER.indexOf(said);
        return at >= 0 ? at + 1 : Integer.parseInt(said.replaceAll("\\D", ""));
    }

    static String plain(String label) {
        return label == null ? "" : label.toLowerCase(Locale.ROOT).replace('’', '\'').replaceAll("[^\\p{L}\\p{N}']+", " ").trim();
    }

    /** How well a label fits what was said: 3 the same, 2 starts with it, 1 has it, 0 not at all. Whole words only. */
    static int fits(String label, Ask ask) {
        String at = plain(label);
        if (at.isEmpty()) return 0;
        // "Allow" is never "Don't allow".
        if (NOT.matcher(at).find() && !NOT.matcher(plain(ask.name())).find()) return 0;
        int best = 0;
        for (String name : names(ask)) {
            if (at.equals(name)) return 3;
            if (at.startsWith(name + " ") && (ask.within() || !PLAYER.contains(name))) best = Math.max(best, 2);
            else if (ask.within() && (" " + at + " ").contains(" " + name + " ")) best = Math.max(best, 1);
        }
        return best;
    }

    private static final Pattern NOT = Pattern.compile("\\b(?:don't|dont|do not|not|never|deny|no)\\b");
    /** Said to the player far more than to the screen: only a button that says just this. */
    private static final List<String> PLAYER = List.of("play", "pause", "next", "previous", "stop", "back", "home");

    /** "Seven" is the key marked 7, and "the search bar" may be called just "Search". */
    private static List<String> names(Ask ask) {
        List<String> out = new ArrayList<>();
        String name = plain(ask.name());
        if (name.isEmpty()) return out;
        out.add(name);
        int number = NUMBERS.indexOf(name);
        if (number >= 0) out.add(String.valueOf(number));
        if (name.equals("ok") || name.equals("okay")) { out.add("ok"); out.add("okay"); }
        return out;
    }

    private static final Pattern MONEY = Pattern.compile(
            "\\b(?:pay|buy|purchase|order now|check ?out|subscribe|transfer|send money|donate|bid"
            + "|(?:place|submit|confirm|complete|finish|authori[sz]e|make|proceed to|continue to) (?:\\w+ ){0,4}(?:orders?|payments?|donation))\\b");
    /** "Confirm" alone says nothing by itself; under a price and an order it is the press that pays.
     *  "Accept" and "Agree" are for cookies and terms, and are left out (review, Dec 12). */
    private static final Pattern BARE = Pattern.compile("^(?:confirm|submit|order|approve|authori[sz]e)(?: and (?:continue|confirm|submit))?$");
    private static final Pattern BASKET = Pattern.compile("\\b(?:total|subtotal|payments?|orders?|basket|cart|checkout)\\b", Pattern.CASE_INSENSITIVE);

    /** A press that may spend money: the phone's own lock is asked first (owner, Dec 12). As HaleyOwnerCheck.spends in Dart. */
    static boolean spends(String label) { return MONEY.matcher(plain(label)).find() || BARE.matcher(plain(label)).matches(); }

    private static final Pattern ASKS = Pattern.compile("^(?:how|why|what|when|where|who)\\b");
    private static final Pattern PRICE = Pattern.compile("\\p{Sc} ?\\d|\\d ?\\p{Sc}|\\b(?:usd|eur|gbp|cad|aud|chf) ?\\d|\\d ?(?:usd|eur|gbp|cad|aud|chf|kr|zł)\\b"
            + "|\\bper (?:week|month|year)\\b|\\d ?/ ?(?:wk|week|mo|month|yr|year)\\b", Pattern.CASE_INSENSITIVE);

    /**
     * Some money words are also free ones: "Subscribe" to a channel, or a title that asks something
     * ("How to buy a house"). Only those need a price in sight to count, in any app. Paying, buying
     * and ordering always count, however long the button's words and whatever else is shown (Dec
     * 12). [screen] is all that can be read there, null when it could not be: the lock is asked.
     */
    static boolean spends(String label, String screen) {
        if (!spends(label)) return false;
        String said = plain(label);
        if (BARE.matcher(said).matches()) return screen == null || screen.isBlank() || PRICE.matcher(screen).find() && BASKET.matcher(screen).find();
        boolean pays = MONEY.matcher(said.replaceAll("\\bsubscribe\\b", " ")).find() && !ASKS.matcher(said).find();
        if (pays || screen == null || screen.isBlank()) return true;
        return PRICE.matcher(label + " " + screen).find();
    }

    private HaleyScreenTapWords() {}
}
