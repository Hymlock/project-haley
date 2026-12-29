package com.local.haley.agent;

import java.util.Locale;

/**
 * A hearing model that does not see where a short sentence ends writes it again and again until it
 * is cut off ("I don't know. I don't know. I don"). Such a loop is written once; what somebody
 * really says twice, or "no, no, no", stays.
 */
public final class HaleySaidOnce {
    private HaleySaidOnce() {}

    public static String of(String text) {
        String t = text.trim();
        if (t.isEmpty()) return t;
        String[] words = t.split("\\s+"), plain = new String[words.length];
        for (int i = 0; i < words.length; i++) plain[i] = words[i].toLowerCase(Locale.ROOT).replaceAll("[^\\p{L}\\p{N}]", "");
        for (int unit = 1; unit * 2 <= words.length; unit++) {
            int i = unit;
            while (i < words.length && plain[i].equals(plain[i % unit])) i++;
            boolean cut = i == words.length - 1 && !plain[i].isEmpty() && plain[i % unit].startsWith(plain[i]);
            if (i < words.length && !cut) continue;
            int times = i / unit;
            if (times >= 4 || times >= 2 && (cut || i % unit != 0)) return String.join(" ", java.util.Arrays.copyOf(words, unit));
        }
        return t;
    }
}
