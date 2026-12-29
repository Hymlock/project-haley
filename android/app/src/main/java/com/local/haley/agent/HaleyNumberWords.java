package com.local.haley.agent;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Numbers as a person says them, for the voice. A voice model that has no rule for digits
 * skips them ("It is Sunday, December at PM"), so nothing reaches a voice as digits: clock
 * times, dates, years, money, decimals, ordinals, long digit strings and plain numbers are
 * all written out. Display text is never changed. Applying it twice changes nothing.
 */
public final class HaleyNumberWords {
    private HaleyNumberWords() {}

    private static final String[] ONES = {"zero", "one", "two", "three", "four", "five", "six", "seven", "eight",
            "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
            "nineteen"};
    private static final String[] TENS = {"", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"};
    private static final String[] ORD_ONES = {"zeroth", "first", "second", "third", "fourth", "fifth", "sixth", "seventh",
            "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth",
            "seventeenth", "eighteenth", "nineteenth"};
    private static final String[] ORD_TENS = {"", "", "twentieth", "thirtieth", "fortieth", "fiftieth", "sixtieth",
            "seventieth", "eightieth", "ninetieth"};
    private static final String[] SCALES = {"", " thousand", " million", " billion", " trillion"};

    /** 0 to 999,999,999,999,999 in words. */
    static String cardinal(long n) {
        if (n < 0) return "minus " + cardinal(-n);
        if (n < 20) return ONES[(int) n];
        if (n < 100) return TENS[(int) (n / 10)] + (n % 10 == 0 ? "" : "-" + ONES[(int) (n % 10)]);
        if (n < 1000) return ONES[(int) (n / 100)] + " hundred" + (n % 100 == 0 ? "" : " " + cardinal(n % 100));
        StringBuilder out = new StringBuilder();
        int scale = 0;
        while (n > 0 && scale < SCALES.length) {
            int part = (int) (n % 1000);
            if (part > 0) out.insert(0, cardinal(part) + SCALES[scale] + (out.length() == 0 ? "" : " "));
            n /= 1000;
            scale++;
        }
        return out.toString().trim();
    }

    static String ordinal(long n) {
        if (n < 20) return ORD_ONES[(int) n];
        if (n < 100) return n % 10 == 0 ? ORD_TENS[(int) (n / 10)] : TENS[(int) (n / 10)] + "-" + ORD_ONES[(int) (n % 10)];
        long rest = n % 100;
        if (rest == 0) return cardinal(n) + "th";
        return cardinal(n - rest) + " " + ordinal(rest);
    }

    /** 1100 to 2099 the way a year is said: "nineteen ninety-nine", "two thousand five", "twenty twenty-six". */
    static String year(int y) {
        int high = y / 100, low = y % 100;
        if (y >= 2000 && y <= 2009) return "two thousand" + (low == 0 ? "" : " " + ONES[low]);
        if (low == 0) return cardinal(high) + " hundred";
        return cardinal(high) + " " + (low < 10 ? "oh " + ONES[low] : cardinal(low));
    }

    private static String digits(String s) {
        StringBuilder out = new StringBuilder();
        for (char c : s.toCharArray()) {
            if (c >= '0' && c <= '9') out.append(out.length() == 0 ? "" : " ").append(ONES[c - '0']);
        }
        return out.toString();
    }

    private static long whole(String s) { return Long.parseLong(s.replace(",", "")); }

    private interface Say { String of(Matcher m); }

    private static String each(String text, Pattern p, Say say) {
        Matcher m = p.matcher(text);
        StringBuffer out = new StringBuffer();
        while (m.find()) {
            String said;
            try { said = say.of(m); } catch (RuntimeException tooBig) { said = null; }
            m.appendReplacement(out, Matcher.quoteReplacement(said == null ? m.group() : said));
        }
        m.appendTail(out);
        return out.toString();
    }

    private static final String MONTH = "(?:January|February|March|April|May|June|July|August|September|October|November|December"
            + "|Jan|Feb|Mar|Apr|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)\\.?";
    private static final Pattern CLOCK = Pattern.compile("(?<![\\d:.])(\\d{1,2}):(\\d{2})(?::\\d{2})?(?![\\d:])(\\s*[AaPp](?:[Mm]\\b|\\.[Mm]\\.))?");
    private static final Pattern HOUR_AMPM = Pattern.compile("(?<![\\d:.,])(\\d{1,2})\\s*([AaPp])(?:[Mm]\\b|\\.[Mm]\\.)");
    private static final Pattern MONTH_DAY = Pattern.compile("\\b(" + MONTH + ")\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b(?![:.]\\d)");
    private static final Pattern DAY_MONTH = Pattern.compile("(?:\\b[Tt]he\\s+)?(?<![\\d:.,])(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?(" + MONTH + ")(?![a-z])");
    private static final Pattern YEAR = Pattern.compile("(?<![\\d.,:$-])(1[1-9]\\d{2}|20\\d{2})(?![\\d,:%]|\\.\\d|\\s*(?:percent|dollars?|euros?|pounds?|yen|degrees|times|plus|equals|minutes?|hours?|days?|years?|miles?|meters?|feet|items?|files?|steps?|people|gigabytes|megabytes|GB|MB|KB|mAh)\\b)");
    private static final Pattern ORDINAL = Pattern.compile("(?<![\\d.,])(\\d{1,9})(?:st|nd|rd|th)\\b");
    private static final Pattern MONEY_WORDS = Pattern.compile("(?<![\\d.,])(\\d[\\d,]*)\\.(\\d{2})\\s+(dollars?|euros?|pounds?)\\b");
    private static final Pattern DECIMAL = Pattern.compile("(?<![\\d.,])(\\d[\\d,]*)\\.(\\d+)(?![\\d.]*\\d)");
    private static final Pattern LONG_DIGITS = Pattern.compile("(?<![\\d.,])\\+?\\d[\\d -]{6,}\\d(?![\\d,.]\\d)");
    private static final Pattern NUMBER = Pattern.compile("(?<![\\d.])(\\d{1,3}(?:,\\d{3})+|\\d+)(?!\\d)");

    public static String say(String text) {
        if (text == null || text.isEmpty()) return "";
        boolean any = false;
        for (int i = 0; i < text.length() && !any; i++) any = text.charAt(i) >= '0' && text.charAt(i) <= '9';
        if (!any) return text;
        String t = text;
        // 10:19 PM, 7:05, 12:00.
        t = each(t, CLOCK, m -> {
            int h = Integer.parseInt(m.group(1)), min = Integer.parseInt(m.group(2));
            if (h > 24 || min > 59) return null;
            String half = m.group(3) == null ? "" : " " + (Character.toUpperCase(m.group(3).trim().charAt(0)) == 'A' ? "A M" : "P M");
            String hour = cardinal(h == 0 && half.isEmpty() ? 0 : h);
            if (min == 0) return half.isEmpty() ? hour + (h == 0 ? " hundred" : " o'clock") : hour + half;
            return hour + " " + (min < 10 ? "oh " + ONES[min] : cardinal(min)) + half;
        });
        t = each(t, HOUR_AMPM, m -> {
            int h = Integer.parseInt(m.group(1));
            return h > 12 ? null : cardinal(h) + (Character.toUpperCase(m.group(2).charAt(0)) == 'A' ? " A M" : " P M");
        });
        // December 6, 6th of December.
        t = each(t, MONTH_DAY, m -> {
            int d = Integer.parseInt(m.group(2));
            return d < 1 || d > 31 ? null : m.group(1) + " " + ordinal(d);
        });
        t = each(t, DAY_MONTH, m -> {
            int d = Integer.parseInt(m.group(1));
            return d < 1 || d > 31 ? null : "the " + ordinal(d) + " of " + m.group(2);
        });
        t = each(t, YEAR, m -> year(Integer.parseInt(m.group(1))));
        t = each(t, ORDINAL, m -> ordinal(Long.parseLong(m.group(1))));
        // 4.50 dollars: four dollars and fifty cents.
        t = each(t, MONEY_WORDS, m -> {
            long units = whole(m.group(1));
            int cents = Integer.parseInt(m.group(2));
            String unit = m.group(3);
            String single = unit.endsWith("s") ? unit.substring(0, unit.length() - 1) : unit;
            String small = single.equals("pound") ? (cents == 1 ? "penny" : "pence") : (cents == 1 ? "cent" : "cents");
            String big = cardinal(units) + " " + (units == 1 ? single : single + "s");
            return cents == 0 ? big : big + " and " + cardinal(cents) + " " + small;
        });
        t = each(t, DECIMAL, m -> cardinal(whole(m.group(1))) + " point " + digits(m.group(2)));
        // Phone numbers, codes, serials: one digit at a time.
        t = each(t, LONG_DIGITS, m -> {
            String raw = m.group();
            String only = raw.replaceAll("\\D", "");
            boolean grouped = raw.contains(" ") || raw.contains("-") || raw.startsWith("+");
            if (!grouped && only.length() <= 15) return null;
            return (raw.startsWith("+") ? "plus " : "") + digits(only);
        });
        t = each(t, NUMBER, m -> {
            String raw = m.group(1);
            String only = raw.replace(",", "");
            if (only.length() > 15) return digits(only);
            if (only.length() > 1 && only.startsWith("0")) return digits(only);
            return cardinal(Long.parseLong(only));
        });
        return t;
    }
}
