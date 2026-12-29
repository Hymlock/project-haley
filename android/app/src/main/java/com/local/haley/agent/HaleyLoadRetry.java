package com.local.haley.agent;

/**
 * When a model whose last load was cut short (the app died mid-load) is tried again. No single
 * failed load ever turns a model off for good (owner, Dec 26: "we need to make sure we have
 * redundancy systems so that doesn't happen again", after one cut-short load on Dec 19 kept the
 * strong listener off for a week). A new install starts fresh; one cut short is retried at once;
 * after that the model rests for an hour, then two, four ... at most a day, and is tried again.
 * Plain Java, checked on the PC. Mark text: "<install stamp> <loads cut short> <last try ms>".
 */
final class HaleyLoadRetry {
    private HaleyLoadRetry() {}

    static final long FIRST_REST_MS = 60L * 60 * 1000;
    static final long LONGEST_REST_MS = 24L * 60 * 60 * 1000;

    /** Loads cut short in a row on this install; 0 for no mark or an older install's. */
    static int cutShort(String mark, long stamp) {
        if (mark == null) return 0;
        String[] p = mark.trim().split(" ");
        try {
            if (p.length >= 2 && Long.parseLong(p[0]) == stamp) return Math.max(0, Integer.parseInt(p[1]));
            return p.length >= 2 ? 0 : 1; // an older install's mark is forgotten; the old empty mark counts once
        } catch (NumberFormatException unreadable) { return 1; }
    }

    static long lastTry(String mark) {
        if (mark == null) return 0;
        String[] p = mark.trim().split(" ");
        try { return p.length >= 3 ? Long.parseLong(p[2]) : 0; } catch (NumberFormatException unreadable) { return 0; }
    }

    /** How long this model rests before the next try, after so many loads cut short. */
    static long rest(int cutShort) {
        if (cutShort < 2) return 0;
        long ms = FIRST_REST_MS << Math.min(cutShort - 2, 10);
        return Math.min(ms, LONGEST_REST_MS);
    }

    /** Milliseconds still to wait before trying; 0 means try now. A clock set back counts as time passed. */
    static long waitMs(String mark, long stamp, long now) {
        int n = cutShort(mark, stamp);
        long at = lastTry(mark), r = rest(n);
        if (r == 0 || at <= 0 || now < at) return 0;
        return Math.max(0, at + r - now);
    }

    static String mark(long stamp, int cutShort, long now) { return stamp + " " + cutShort + " " + now; }
}
