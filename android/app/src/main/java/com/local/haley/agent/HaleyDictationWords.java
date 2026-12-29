package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Dictation into another app's box: what a spoken phrase is, and how it joins what is already there. */
public final class HaleyDictationWords {
    enum Kind { TEXT, STOP, SCRATCH, DELETE_WORD, READ_BACK, CONTINUE }
    /** @param stop the phrase ended in "stop dictating": [text] is typed, then it is over */
    record Step(Kind kind, String text, boolean stop) {}

    private static final String HER = "(?:(?:hey |ok |okay )?ha(?:y|i)?l(?:ey|ee|y|ie)[ ,]+)?";
    private static final String OVER = "(?:stop|end|finish|quit) (?:the )?(?:dictating|dictation)";
    private static final Pattern STOP = Pattern.compile("^" + HER + "(?:" + OVER + "|stop (?:listening|typing)|(?:i'?m|i am) (?:done|finished)(?: dictating)?)(?: please| now)?$");
    private static final Pattern SCRATCH = Pattern.compile("^" + HER + "(?:scratch|delete|erase|undo|take back) that$");
    private static final Pattern DELETE_WORD = Pattern.compile("^" + HER + "(?:delete|erase|scratch|remove) (?:the |that )?last word$");
    private static final Pattern READ_BACK = Pattern.compile("^" + HER + "read (?:(?:that|it) back(?: to me)?|back (?:that|it|what i said))$");
    private static final Pattern CONTINUE = Pattern.compile("^" + HER + "(?:continue|keep going|carry on|type|dictate) here$");
    private static final Pattern TRAILING = Pattern.compile("(?is)^(.*?)[\\s,.]+" + HER + OVER + "[.!]*$");

    static Step parse(String heard) {
        String said = heard == null ? "" : heard.trim();
        String plain = said.toLowerCase(Locale.ROOT).replace('’', '\'').replaceAll("[.!?,]+$", "").replaceAll("\\s+", " ");
        if (STOP.matcher(plain).matches()) return new Step(Kind.STOP, "", true);
        if (SCRATCH.matcher(plain).matches()) return new Step(Kind.SCRATCH, "", false);
        if (DELETE_WORD.matcher(plain).matches()) return new Step(Kind.DELETE_WORD, "", false);
        if (READ_BACK.matcher(plain).matches()) return new Step(Kind.READ_BACK, "", false);
        if (CONTINUE.matcher(plain).matches()) return new Step(Kind.CONTINUE, "", false);
        Matcher end = TRAILING.matcher(said);
        return end.matches() ? new Step(Kind.TEXT, marks(end.group(1)), true) : new Step(Kind.TEXT, marks(said), false);
    }

    // "The period after the war", "a comma", "my dash": a word being talked about, not a mark being asked for.
    private static final String NAMED = "(?<!\\b(?:a|an|the|this|that|each|every|any|my|your|our|his|her|their|one|no|time|trial|grace) )";
    private static final String[][] MARKS = {
            {"full stop|period(?! of\\b)", "."}, {"question mark", "?"}, {"exclamation (?:mark|point)", "!"},
            {"semi ?colon", ";"}, {"colon", ":"}, {"comma", ","}};

    /** Spoken marks written as marks, and every sentence after the first begun with a capital. */
    static String marks(String said) {
        String t = said.trim();
        t = t.replaceAll("(?i)[ \\t]*,?[ \\t]*\\bnew paragraph\\b[,.]?[ \\t]*", "\n\n").replaceAll("(?i)[ \\t]*,?[ \\t]*\\bnew ?line\\b[,.]?[ \\t]*", "\n");
        for (String[] m : MARKS)
            t = t.replaceAll("(?i)[ ,.]*" + "(?<=^|[ ,.\\n])" + NAMED + "\\b(?:" + m[0] + ")\\b[,.]?", Matcher.quoteReplacement(m[1]));
        t = t.replaceAll("(?i) +" + NAMED + "dash\\b[,.]? *", " - ");
        t = t.replaceAll("([.?!,;:])[.,]+", "$1").replaceAll("\\bi\\b(?=$|[ ',?!;:]|\\.(?!\\w))", "I");
        Matcher begin = Pattern.compile("(?:[.?!] +|\\n)\\p{Ll}").matcher(t);
        StringBuilder out = new StringBuilder();
        while (begin.find()) begin.appendReplacement(out, Matcher.quoteReplacement(begin.group().toUpperCase(Locale.ROOT)));
        return begin.appendTail(out).toString();
    }

    private static final Pattern SMALL = Pattern.compile("^(?:The|A|An|And|But|So|Or|It|This|That|These|Those|We|You|He|She|They|My|Your|Our|If|When|Then|Because|To|For|In|On|At|With|Of|As|Is|Are|Was|There|Not|Just|Also)\\b(?!')");

    /** [piece] as it goes in after [before]: a space where one belongs, a capital where a sentence begins. */
    public static String join(String before, String piece) {
        if (piece.isEmpty()) return piece;
        String seen = before.stripTrailing();
        boolean begins = seen.isEmpty() || ".?!".indexOf(seen.charAt(seen.length() - 1)) >= 0 || before.substring(seen.length()).indexOf('\n') >= 0;
        String p = piece;
        if (begins) p = p.substring(0, 1).toUpperCase(Locale.ROOT) + p.substring(1);
        else if (SMALL.matcher(p).find()) p = p.substring(0, 1).toLowerCase(Locale.ROOT) + p.substring(1);
        boolean tight = before.isEmpty() || Character.isWhitespace(before.charAt(before.length() - 1))
                || "([{\"'“‘@#/".indexOf(before.charAt(before.length() - 1)) >= 0 || ".,?!;:\n".indexOf(p.charAt(0)) >= 0;
        return tight ? p : " " + p;
    }

    /** How much of the end of [typed] is its last word, with the space before it. */
    static int lastWord(String typed) {
        Matcher m = Pattern.compile("\\s*\\S+\\s*$").matcher(typed);
        return m.find() ? typed.length() - m.start() : typed.length();
    }

    private HaleyDictationWords() {}
}
