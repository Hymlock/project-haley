package com.local.haley.agent;

import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Exact words from the current wake-card turn only; never called for model output. */
final class HaleyScreenVisionWords {
    enum Ask { READ, DESCRIBE, OLD_SHOT, SOLVER, CHART, NONE }
    private static final Pattern FRESH = Pattern.compile(
        "^(?:(?:take|grab|capture) (?:a )?(?:screenshot|screen shot|screen capture)(?: of (?:the|my|this) screen)?"
        + "|screenshot(?: this| that| the screen)?) (?:and |then |and then )"
        + "(read (?:it|the text)(?: to me| aloud| out loud)?|tell me what it says|describe it|tell me what (?:is|s) (?:in|on) it)$");
    private static final Pattern DIRECT = Pattern.compile(
        "^(read|describe) (?:what(?: is|s) on )?(?:my|the|this) screen(?: to me| aloud| out loud)?$");
    private static final Pattern OLD = Pattern.compile(
        "^(?:read|describe|what(?: is|s) (?:in|on)) (?:my last|the last|last|this|that|my|the) (?:screenshot|screen shot)(?: to me| aloud| out loud)?$");
    private static final Pattern SOLVER = Pattern.compile(
        "^(?:open (?:the )?optical solver|solve (?:this|this math problem|this equation|the problem on my screen))$");
    private static final Pattern CHART = Pattern.compile(
        "^(?:open (?:the )?ocr chart|(?:make|create|draw) (?:a )?chart (?:from|of) (?:the|my|this|that) (?:screen|screenshot|screen shot|photo))$");
    static Ask parse(String input) {
        if (input == null || input.length() > 200) return Ask.NONE;
        String text = input.toLowerCase(Locale.ROOT).trim().replace("\u2019", "'")
            .replaceFirst("[.!?]+$", "").replaceAll("\\s+", " ")
            .replaceFirst("^(?:(?:hey )?haley[ ,]+|please |can you |could you )+", "")
            .replaceFirst(" please$", "").replace("what's", "what is").replace("whats", "what is").trim();
        Matcher fresh = FRESH.matcher(text);
        if (fresh.matches()) return fresh.group(1).startsWith("read") || fresh.group(1).endsWith("says") ? Ask.READ : Ask.DESCRIBE;
        Matcher direct = DIRECT.matcher(text);
        if (direct.matches()) return direct.group(1).equals("read") ? Ask.READ : Ask.DESCRIBE;
        if (OLD.matcher(text).matches()) return Ask.OLD_SHOT;
        if (SOLVER.matcher(text).matches()) return Ask.SOLVER;
        if (CHART.matcher(text).matches()) return Ask.CHART;
        return Ask.NONE;
    }
    private HaleyScreenVisionWords() {}
}
