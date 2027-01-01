package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;

/**
 * A reply cut at its sentence ends, so the first one can be heard while the rest is still being
 * worked out (owner's phone, Dec 12: five seconds of silence before a four-sentence answer).
 * Nothing is added or lost: the parts, joined with a space, are the reply.
 */
final class HaleySpeechParts {
    private HaleySpeechParts() { }

    /** Shorter than this a part sounds clipped, so it is said together with the next. */
    private static final int FIRST = 24, NEXT = 60, LONG = 160;
    /** A first sentence longer than this is said from a comma at least this far in. */
    private static final int FIRST_LONG = 90, FIRST_PAUSE = 30;

    static List<String> split(String text) {
        List<String> out = new ArrayList<>();
        String t = text.trim().replaceAll("\\s+", " ");
        int from = 0;
        for (int i = 0; i < t.length() - 1; i++) {
            int least = out.isEmpty() ? FIRST : NEXT;
            if (i + 1 - from < least || t.charAt(i + 1) != ' ') continue;
            char c = t.charAt(i);
            boolean ends = c == '!' || c == '?' || c == '…' || c == '.' && !shortened(t, i);
            // A very long sentence may also pause at a comma or semicolon.
            boolean pause = (c == ',' || c == ';' || c == ':') && i - from > LONG / 2 && sentenceEnd(t, i) - from > LONG;
            // The first part is what she waits for before saying anything: a long first sentence
            // is said from its first comma, so her voice starts sooner (RedMagic, Dec 30: a 160
            // character first sentence took 5 s to be ready).
            if (out.isEmpty() && (c == ',' || c == ';' || c == ':') && i - from >= FIRST_PAUSE
                    && sentenceEnd(t, i) - from > FIRST_LONG) pause = true;
            if (!ends && !pause) continue;
            out.add(t.substring(from, i + 1));
            from = i + 2;
        }
        if (from < t.length()) {
            String rest = t.substring(from);
            if (rest.length() < FIRST && !out.isEmpty()) out.set(out.size() - 1, out.get(out.size() - 1) + " " + rest);
            else out.add(rest);
        }
        return out;
    }

    private static int sentenceEnd(String t, int at) {
        for (int i = at; i < t.length(); i++) {
            char c = t.charAt(i);
            if (c == '!' || c == '?' || c == '.' && (i + 1 == t.length() || t.charAt(i + 1) == ' ') && !shortened(t, i)) return i;
        }
        return t.length();
    }

    /** "Dr.", "a.m.", "J. Smith": a dot that does not end the sentence. */
    private static boolean shortened(String t, int dot) {
        int s = dot;
        while (s > 0 && t.charAt(s - 1) != ' ') s--;
        String w = t.substring(s, dot).toLowerCase(java.util.Locale.ROOT);
        return w.length() <= 1 && !w.matches("[0-9]") || w.matches("(?:mr|mrs|ms|dr|st|vs|etc|jr|sr|prof|gen|no|inc|ltd|co|approx|e\\.g|i\\.e|a\\.m|p\\.m|u\\.s|u\\.k)");
    }
}
