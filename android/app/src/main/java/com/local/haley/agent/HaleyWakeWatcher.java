package com.local.haley.agent;

import java.util.Arrays;
import java.util.Locale;

/**
 * Step A, watch only: follows each wake as one episode keyed by its attempt ID and works out
 * its labels, changing nothing about how she wakes. Per-frame scores live only in a RAM ring.
 * Interaction proxies are never training truth: a positive needs the attempt ID, a request
 * carried out, no media at the wake moment and the checker agreeing; a false wake needs a
 * wake-directed denial as the first words within 3 s and a checker that ran and did not
 * confirm. Everything else is unknown. Plain Java, no I/O.
 */
final class HaleyWakeWatcher {
    static final int FOCUS_NONE = 0, FOCUS_MEDIA = 1, FOCUS_DUCKED = 2, FOCUS_MUTED = 4, FOCUS_OWN_VOICE = 8;
    static final int CHECKER_NOT_RUN = 0, CHECKER_AGREE = 1, CHECKER_NO = 2, CHECKER_ERROR = 3;
    static final int PROXY_NONE = 0, PROXY_CARRIED_OUT = 1, PROXY_SILENCE = 2, PROXY_SWIPE = 3, PROXY_CANCEL = 4, PROXY_STOPPED = 5;
    static final int LABEL_UNKNOWN = -1, LABEL_FALSE = 0, LABEL_POSITIVE = 1;
    static final long DENIAL_MS = 3000, REPEAT_MS = 4000, BURST_MS = 10_000;
    /** Wakes inside BURST_MS that make a burst (not counted at all). */
    static final int BURST = 3;
    /** A near miss is a separate peak at or above this share of the line, under the line. */
    static final float REPEAT_FLOOR = 0.6f;
    static final int RING = 128;
    /**
     * The label rules as switches, so the household test can show what each one does
     * (HaleyWakeHouseholdTest). As the owner decided on Dec 13: a wake with no input at all is
     * a false wake; a request after a wake makes it real without the checker also agreeing; a
     * moment only the challenger would have taken is a real wake when a real wake follows
     * within REPEAT_MS.
     */
    static boolean SILENCE_IS_FALSE = true, REQUEST_NEEDS_CHECKER = false, REPEAT_CONFIRMS = true;
    /** Woken again within this much listening after an unanswered wake, with a request following: the first was real. */
    static final long AGAIN_MS = 8000;
    private static final String[] DENIALS = {"not you", "i wasn t talking to you", "i wasnt talking to you",
            "i was not talking to you", "wrong one", "false alarm", "go away"};
    private static final String[] CANCELS = {"never mind", "nevermind", "cancel", "forget it", "no"};

    static final class Episode {
        long attempt, at;
        boolean eligible, denied, explicitFalseWake, burst;
        /** 1 a repeat was detected, 0 none, -1 unknown (no scores). */
        int repeat = -1;
        int focus, checker = CHECKER_NOT_RUN, proxy = PROXY_NONE;
        float[] features;
        /** The detector's score at the wake and the frozen extractor's features of its ring (null until they are worked out). */
        float base = Float.NaN;
        float[] x;
        int version;

        /** This wake came within REPEAT_MS of a moment only the challenger would have taken (the owner saying it again). */
        boolean afterShadow;
        /** The recorded clip of this wake, already sealed (null: none). */
        byte[] clip;
        /** Nothing could be heard after it for a technical reason (microphone not open, an error, locked, closed by the system). */
        boolean technical;
        /** She was woken again within a few seconds and a request followed: this wake was real. */
        boolean confirmed;
        /** A request was carried out but the owner stopped her within CUT_OFF_MS of the wake (Dec 27). */
        boolean cutOff;

        /**
         * A wake while media played (an audiobook in the car, Dec 19-23) is never a clean real
         * example, but when nobody wanted her it is a clean false one: "false wake" or "not you",
         * no input at all, or stopped by the owner, and the checker did not hear her name. Before
         * Dec 27 every wake during media was thrown away, so she could never learn the book.
         */
        boolean mediaFalse() {
            if (focus != FOCUS_MEDIA || burst || confirmed || technical || checker == CHECKER_AGREE) return false;
            if (explicitFalseWake || denied) return true;
            return proxy == PROXY_SILENCE || proxy == PROXY_STOPPED;
        }

        /**
         * What this wake was (owner, Dec 13). False: "not you" and the like, or no input at
         * all after it. Real: a request followed; or nothing followed but the second detector
         * (the checker) also heard the word, or she was woken again within a few seconds and a
         * request followed. Not known: anything else, and every technical failure.
         */
        int label() {
            if (!eligible) return mediaFalse() ? LABEL_FALSE : LABEL_UNKNOWN;
            if (confirmed) return LABEL_POSITIVE;
            if (denied) return LABEL_FALSE;
            if (proxy == PROXY_CARRIED_OUT && focus == FOCUS_NONE) {
                // Stopped by the owner within seconds: what was "carried out" was most often a
                // voice nearby or an audiobook (Dec 19-23: 16 such wakes were learned as real).
                // Not known, unless the second detector also heard her name.
                if (cutOff && checker != CHECKER_AGREE) return LABEL_UNKNOWN;
                return REQUEST_NEEDS_CHECKER && checker != CHECKER_AGREE ? LABEL_UNKNOWN : LABEL_POSITIVE;
            }
            if (technical) return LABEL_UNKNOWN;
            // Nothing asked, or the owner stopped her: false, unless the second detector clearly heard
            // her name (owner, Dec 13 and 14). A quick re-wake with a request confirms it instead (HaleyWakeLoop.close).
            if (proxy == PROXY_SILENCE && SILENCE_IS_FALSE) return checker == CHECKER_AGREE ? LABEL_POSITIVE : LABEL_FALSE;
            if (proxy == PROXY_STOPPED) return checker == CHECKER_AGREE ? LABEL_UNKNOWN : LABEL_FALSE;
            return LABEL_UNKNOWN;
        }
    }

    private final long[] frameAt = new long[RING];
    private final float[] frameScore = new float[RING];
    private int head, size;
    private long session = Long.MIN_VALUE, lastSeq = Long.MIN_VALUE;
    private final long[] wakes = new long[BURST];
    private int wakeCount;
    private long nextAttempt = 1;
    private Episode open;

    /** Attempt IDs continue from here (one past the last recorded). */
    synchronized void startAt(long attempt) { nextAttempt = Math.max(1, attempt); }

    /**
     * One completed frame's score. A new session or an old sequence number never joins the
     * ring; a non-finite score is an invalid frame and is not kept.
     */
    synchronized void frame(long frameSession, long seq, float score, long now) {
        if (frameSession != session) { clearFrames(); session = frameSession; lastSeq = Long.MIN_VALUE; }
        if (seq <= lastSeq) return;
        lastSeq = seq;
        if (!Float.isFinite(score)) return;
        frameAt[head] = now;
        frameScore[head] = score;
        head = (head + 1) % RING;
        if (size < RING) size++;
    }

    /** Re-arm, phrase change or error: scores are cleared, never carried over. */
    synchronized void rearm() { clearFrames(); session = Long.MIN_VALUE; lastSeq = Long.MIN_VALUE; }

    /** Drops everything in RAM (pause, off, word change). */
    synchronized void reset() {
        rearm();
        open = null;
        Arrays.fill(wakes, 0);
        wakeCount = 0;
    }

    private void clearFrames() {
        Arrays.fill(frameAt, 0);
        Arrays.fill(frameScore, 0);
        head = size = 0;
    }

    /**
     * A wake at [now]. Returns the previous episode if one was still open (it ends unknown),
     * else null; the new attempt ID is openAttempt(). [threshold] is NaN for the spotter.
     */
    synchronized Episode wake(long now, int focus, float threshold, float[] features) {
        Episode previous = open;
        Episode e = new Episode();
        e.attempt = nextAttempt++;
        e.at = now;
        e.focus = focus;
        e.features = features == null ? null : features.clone();
        System.arraycopy(wakes, 0, wakes, 1, BURST - 1);
        wakes[0] = now;
        wakeCount = Math.min(BURST, wakeCount + 1);
        boolean burst = wakeCount == BURST && now - wakes[BURST - 1] <= BURST_MS;
        e.burst = burst;
        e.eligible = focus == FOCUS_NONE && !burst;
        e.repeat = Float.isFinite(threshold) && threshold > 0f ? (nearMissBefore(now, threshold) ? 1 : 0) : -1;
        clearFrames();
        open = e;
        return previous;
    }

    /** A separate near-miss peak in the REPEAT_MS before the wake, apart from the wake's own rise. */
    private boolean nearMissBefore(long now, float threshold) {
        float floor = threshold * REPEAT_FLOOR;
        int k = size - 1;
        while (k >= 0 && frameScore[index(k)] >= floor) k--; // the wake's own rise
        boolean gap = false;
        for (; k >= 0; k--) {
            int i = index(k);
            if (now - frameAt[i] > REPEAT_MS) break;
            float s = frameScore[i];
            if (s < floor) gap = true;
            else if (gap && s < threshold) return true;
        }
        return false;
    }

    private int index(int k) { return (head - size + k + RING) % RING; }

    synchronized long openAttempt() { return open == null ? 0 : open.attempt; }

    private Episode match(long attempt) { return open != null && open.attempt == attempt ? open : null; }

    /** A route carried out a request under this attempt. */
    synchronized void carriedOut(long attempt) {
        Episode e = match(attempt);
        // A denial or a cancel as the first words is never turned into a request by what follows.
        if (e != null && !e.denied && e.proxy != PROXY_CANCEL) e.proxy = PROXY_CARRIED_OUT;
    }

    /** Silence, a swipe or a cancel (never training truth). */
    synchronized void dismissed(long attempt, int proxy) {
        Episode e = match(attempt);
        if (e != null && e.proxy != PROXY_CARRIED_OUT && proxy > PROXY_CARRIED_OUT && proxy <= PROXY_STOPPED) e.proxy = proxy;
    }

    /** The owner stopped her soon after a request under this attempt (see Episode.cutOff). */
    synchronized void cutOff(long attempt) {
        Episode e = match(attempt);
        if (e != null && e.proxy == PROXY_CARRIED_OUT) e.cutOff = true;
    }

    /** The owner said "false wake" (Dec 19): a confirmed false wake, whenever in the turn it was said. */
    synchronized void falseWake(long attempt) {
        Episode e = match(attempt);
        if (e != null) { e.explicitFalseWake = true; e.denied = true; e.proxy = PROXY_STOPPED; }
    }

    /** The first words heard after the wake, [msAfterWake] after it. Words are never kept. */
    synchronized void heard(long attempt, String firstWords, long msAfterWake) {
        Episode e = match(attempt);
        if (e == null) return;
        String words = " " + HaleyWakeWord.normalize(firstWords) + " ";
        if (msAfterWake >= 0 && msAfterWake <= DENIAL_MS) {
            for (String d : DENIALS) if (words.startsWith(" " + d + " ")) { e.denied = true; return; }
        }
        for (String c : CANCELS) {
            if (words.startsWith(" " + c + " ")) { dismissed(attempt, PROXY_CANCEL); return; }
        }
    }

    /** The open attempt follows a moment only the challenger would have taken. */
    synchronized void afterShadow(long attempt) {
        Episode e = match(attempt);
        if (e != null) e.afterShadow = true;
    }

    /** The checker's verdict on this attempt (its own frozen copy on the loop's own ring). */
    synchronized void checker(long attempt, int result) {
        Episode e = match(attempt);
        if (e != null && result >= CHECKER_NOT_RUN && result <= CHECKER_ERROR) e.checker = result;
    }

    /** The wake's own example: the detector's score and the extractor's features. */
    synchronized void example(long attempt, float base, float[] x, int version) { example(attempt, base, x, version, null); }

    /** With the wake's recorded clip, already sealed. */
    synchronized void example(long attempt, float base, float[] x, int version, byte[] clip) {
        Episode e = match(attempt);
        if (e == null || x == null || version <= 0) return;
        e.base = base; e.x = x.clone(); e.version = version; e.clip = clip;
    }

    /** Nothing could be heard after this wake for a technical reason: it says nothing about the wake. */
    synchronized void technical(long attempt) {
        Episode e = match(attempt);
        if (e != null) e.technical = true;
    }

    /** Ends the attempt; null when it is not the open one. */
    synchronized Episode end(long attempt) {
        Episode e = match(attempt);
        if (e != null) open = null;
        return e;
    }

    /**
     * One episode as a ledger row: attempt, eligible, repeat, focus (1: media playing), checker,
     * proxy, denied, label, and (Dec 27) the detector's score at the wake ("" when unknown), so
     * the line can be tuned on the phone's own wakes instead of guessed.
     */
    static String row(String tag, Episode e) {
        return tag + "," + e.attempt + "," + (e.eligible ? 1 : 0) + "," + e.repeat + "," + e.focus + ","
                + e.checker + "," + e.proxy + "," + (e.denied ? 1 : 0) + "," + e.label() + ","
                + (Float.isFinite(e.base) ? String.format(Locale.ROOT, "%.4f", e.base) : "");
    }

    static String features(float[] x) {
        if (x == null) return "0";
        StringBuilder b = new StringBuilder().append(x.length);
        for (float v : x) b.append(',').append(String.format(Locale.ROOT, "%.5f", Float.isFinite(v) ? v : 0f));
        return b.toString();
    }
}
