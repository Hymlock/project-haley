package com.local.haley.agent;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Locale;

/**
 * The stable ID of a wake word. "Haley" is always "haley"; a custom word is "w-" and 16 hex
 * digits of a hash of its normalized spelling, so stores, records and events never hold the
 * word itself. Plain Java.
 */
final class HaleyWakeWord {
    static final String HALEY = "haley";

    private HaleyWakeWord() { }

    /** Lower case letters and single spaces only. */
    static String normalize(String phrase) {
        if (phrase == null) return "";
        return phrase.toLowerCase(Locale.ROOT).replaceAll("[^a-z ]", " ").trim().replaceAll(" +", " ");
    }

    /** The word's stable ID, or "" when the phrase has no letters. */
    static String id(String phrase) {
        String n = normalize(phrase);
        if (n.isEmpty()) return "";
        if (n.equals(HALEY)) return HALEY;
        return "w-" + sha256(n).substring(0, 16);
    }

    static boolean isHaley(String id) { return HALEY.equals(id); }

    static String sha256(String text) {
        try {
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(text.getBytes(StandardCharsets.UTF_8));
            StringBuilder hex = new StringBuilder(hash.length * 2);
            for (byte b : hash) hex.append(String.format(Locale.ROOT, "%02x", b & 0xff));
            return hex.toString();
        } catch (NoSuchAlgorithmException impossible) {
            throw new IllegalStateException(impossible);
        }
    }
}
