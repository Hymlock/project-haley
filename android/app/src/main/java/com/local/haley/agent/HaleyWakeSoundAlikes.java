package com.local.haley.agent;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/**
 * Sound-alikes of a wake phrase that she should ignore, for the starter set: one sound changed
 * (the first consonants or the first vowel of the last word) and rhyming names. Made in memory
 * from the phrase, never stored. Deterministic. Plain Java.
 */
final class HaleyWakeSoundAlikes {
    static final int CAP = 8;
    private static final String[] ONSETS = {"b", "d", "k", "m", "p", "r", "s", "t", "h", "l", "n", "f"};
    private static final String VOWELS = "aeiou";
    private static final String[] NAMES = {
        "kaylee", "harley", "hallie", "bailey", "kylie", "riley", "haley", "dailey", "paley", "charlie",
        "marley", "carly", "holly", "molly", "polly", "sally", "jarvis", "marvin", "travis", "mavis",
        "alexa", "alexis", "alex", "felix", "jason", "mason", "carson", "allison", "madison", "harrison",
        "computer", "commuter", "peter", "walter", "friday", "monday", "sunday", "tuesday", "andy", "sandy",
        "mandy", "randy", "candy", "eddie", "teddy", "freddy", "betty", "jenny", "penny", "kenny",
        "henry", "sherry", "jerry", "terry", "gary", "mary", "harry", "barry", "larry", "carrie"};

    private HaleyWakeSoundAlikes() { }

    /** Up to CAP sound-alikes of [phrase], none equal to it once normalized. */
    static List<String> of(String phrase) {
        String norm = HaleyWakeWord.normalize(phrase);
        List<String> out = new ArrayList<>();
        if (norm.isEmpty()) return out;
        int split = norm.lastIndexOf(' ');
        String head = split < 0 ? "" : norm.substring(0, split + 1), last = norm.substring(split + 1);
        Set<String> seen = new LinkedHashSet<>();
        int firstVowel = firstVowel(last);
        String onset = firstVowel < 0 ? last : last.substring(0, firstVowel), rest = firstVowel < 0 ? "" : last.substring(firstVowel);
        // One sound changed: the first consonants of the last word.
        int start = Math.abs(last.hashCode()) % ONSETS.length;
        for (int i = 0; i < ONSETS.length && seen.size() < 4 && !rest.isEmpty(); i++) {
            String o = ONSETS[(start + i) % ONSETS.length];
            if (!o.equals(onset)) seen.add(head + o + rest);
        }
        // One sound changed: the first vowel.
        if (firstVowel >= 0) {
            char v = last.charAt(firstVowel);
            int added = 0;
            for (int i = 0; i < VOWELS.length() && added < 2; i++) {
                char w = VOWELS.charAt(i);
                if (w != v && seen.add(head + last.substring(0, firstVowel) + w + last.substring(firstVowel + 1))) added++;
            }
        }
        // Rhyming names: same ending as the last word.
        for (int len = Math.min(4, last.length() - 1); len >= 2 && seen.size() < CAP + 2; len--) {
            String end = last.substring(last.length() - len);
            for (String name : NAMES) if (name.endsWith(end) && !name.equals(last)) seen.add(head + name);
        }
        for (String s : seen) {
            String n = HaleyWakeWord.normalize(s);
            if (!n.isEmpty() && !n.equals(norm) && !out.contains(n)) out.add(n);
            if (out.size() == CAP) break;
        }
        return out;
    }

    private static int firstVowel(String word) {
        for (int i = 0; i < word.length(); i++) if (VOWELS.indexOf(word.charAt(i)) >= 0 || (i > 0 && word.charAt(i) == 'y')) return i;
        return -1;
    }
}
