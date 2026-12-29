package com.local.haley.agent;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * The last step before a native voice speaks (wake panel, Kokoro, bundled voice): what a
 * person would say out loud, nothing else. Kept in step with haleySayable() and
 * haleySpeechText() in lib/services/haley_speech_text.dart; the rules follow the usual
 * text-to-speech normalisers (Kokoro/misaki, NeMo text processing): emoji dropped, quote
 * marks and brackets not read, symbols with meaning said as words. Display text is never
 * changed. Applying it twice changes nothing.
 */
public final class HaleySpeechClean {
    private HaleySpeechClean() {}

    private static final Pattern FENCE = Pattern.compile("(?s)```.*?(?:```|$)|~~~.*?(?:~~~|$)");
    private static final Pattern LINK = Pattern.compile("\\[([^\\]]*)\\]\\([^)]*\\)");
    private static final Pattern URL = Pattern.compile("(?i)\\b(?:https?://|www\\.)\\S+");
    private static final Pattern LINE_MARK = Pattern.compile("(?m)^\\s*(?:#{1,6}\\s+|[-*+]\\s+(?:\\[[ xX]\\]\\s+)?|\\d+[.)]\\s+|>\\s*)");
    private static final Pattern EMOTICON = Pattern.compile("(?:^|(?<=\\s))[:;=8][-^o]?[)(DPpOo3/\\\\|\\]\\[*]+(?=\\s|$|[.,!?])");
    private static final Pattern MONEY = Pattern.compile("([$€£¥])\\s?(\\d[\\d,]*(?:\\.\\d+)?)");

    public static String forSpeech(String text) {
        if (text == null || text.isEmpty()) return "";
        String t = text.replace("\r\n", "\n").replace('\r', '\n');
        // Markdown the chat model writes.
        t = FENCE.matcher(t).replaceAll(" There is a code example on screen. ");
        t = LINK.matcher(t).replaceAll("$1");
        t = URL.matcher(t).replaceAll("a link");
        t = LINE_MARK.matcher(t).replaceAll("");
        // A line break is a pause.
        t = t.replaceAll("\\s*\\n+\\s*", ". ");
        t = dropEmoji(t);
        t = EMOTICON.matcher(t).replaceAll(" ");
        // Symbols with meaning, said as words.
        t = t.replaceAll("(\\d)\\s*%", "$1 percent");
        Matcher m = MONEY.matcher(t);
        StringBuffer sb = new StringBuffer();
        while (m.find()) {
            String amount = m.group(2);
            boolean one = amount.equals("1") || amount.equals("1.00");
            String unit;
            switch (m.group(1)) {
                case "$": unit = one ? "dollar" : "dollars"; break;
                case "€": unit = one ? "euro" : "euros"; break;
                case "£": unit = one ? "pound" : "pounds"; break;
                default: unit = "yen";
            }
            m.appendReplacement(sb, Matcher.quoteReplacement(amount + " " + unit));
        }
        m.appendTail(sb);
        t = sb.toString();
        t = t.replaceAll("(\\d)\\s*°\\s*C\\b", "$1 degrees Celsius")
                .replaceAll("(\\d)\\s*°\\s*F\\b", "$1 degrees Fahrenheit")
                .replace("°", " degrees")
                .replaceAll("#\\s?(\\d)", "number $1")
                .replaceAll("(?<=\\d)\\s*\\+\\s*(?=\\d)", " plus ")
                .replaceAll("(?<=\\d)\\s*=\\s*(?=\\d)", " equals ")
                .replaceAll("(?<=\\d)\\s*[×x*]\\s*(?=\\d)", " times ")
                .replaceAll("(?<=\\d)\\s*÷\\s*(?=\\d)", " divided by ")
                .replaceAll("(?<=\\d)\\s*-\\s*(?=\\d+\\s*(?:am|pm|percent|minutes?|hours?|days?|years?)\\b)", " to ")
                .replaceAll("(?:^|(?<=\\s))~\\s*(?=\\d)", "about ")
                .replaceAll("\\s*(?:->|=>|→|⟶)\\s*", " to ")
                .replace("&", " and ")
                .replaceAll("(\\w)@(\\w)", "$1 at $2")
                .replace("@", " at ")
                .replaceAll("([A-Za-z])/([A-Za-z])", "$1 $2")
                .replace("…", ".")
                .replaceAll("\\.{2,}", ".")
                .replaceAll("\\s*[—–]\\s*", ", ");
        // Curly apostrophes inside words stay ("don’t"); every other quote mark goes.
        t = t.replaceAll("(?<=\\p{L})[’‘`´](?=\\p{L})", "'")
                .replaceAll("[\"“”„‟«»‹›]", "")
                .replaceAll("(?:^|(?<=[\\s(\\[]))['‘’`]|['‘’`](?=[\\s.,!?;:)\\]]|$)", "");
        // No digit reaches a voice: a voice with no rule for digits skips them.
        t = HaleyNumberWords.say(t);
        // Brackets and leftover marks are not read.
        t = t.replaceAll("[()\\[\\]{}<>|\\\\^*_~`]", " ");
        return t.replaceAll("\\s+", " ")
                .replaceAll("\\s+([.,!?;:])", "$1")
                .replaceAll("([.,!?;:])(?:\\s*[.,;:])+", "$1")
                .replaceAll("^[\\s.,;:!?]+", "")
                .trim();
    }

    /** Emoji and pictographs, their joiners, variation selectors, skin tones, flags, keycaps, tags. */
    static String dropEmoji(String s) {
        StringBuilder out = new StringBuilder(s.length());
        int i = 0;
        while (i < s.length()) {
            int cp = s.codePointAt(i);
            i += Character.charCount(cp);
            boolean emoji = cp == 0x200D || cp == 0xFE0E || cp == 0xFE0F || cp == 0x20E3
                    || (cp >= 0x1F000 && cp <= 0x1FAFF)   // pictographs, emoticons, transport, flags, skin tones
                    || (cp >= 0x2600 && cp <= 0x27BF)     // misc symbols, dingbats
                    || (cp >= 0x2B00 && cp <= 0x2BFF)     // arrows and stars used as emoji
                    || (cp >= 0xE0020 && cp <= 0xE007F)   // tag sequences
                    || cp == 0x2122 || cp == 0x00A9 || cp == 0x00AE || cp == 0x203C || cp == 0x2049
                    || (cp >= 0x2190 && cp <= 0x21FF && cp != 0x2192) // arrows except →, which says "to"
                    || (cp >= 0x2300 && cp <= 0x23FF);    // watch, hourglass, keyboard, play buttons
            if (emoji) out.append(' ');
            else out.appendCodePoint(cp);
        }
        return out.toString();
    }
}
