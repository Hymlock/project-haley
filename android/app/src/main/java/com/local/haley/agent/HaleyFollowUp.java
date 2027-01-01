package com.local.haley.agent;

import java.util.Locale;
import java.util.Map;

/**
 * How long Haley goes on listening after her own reply, without her name being said again (owner,
 * Dec 11: "If it finds that I'm saying Haley over and over again should it just stay active as it
 * learns to?"). She learns it from what happens: her name said again right after a reply makes the
 * time longer, being sent away or nobody speaking makes it shorter. What is said then is never judged here:
 * it is an ordinary turn, as if her name had been said (owner, Dec 12). Only lengths are kept, never words or
 * sound. Plain Java, so the PC checks run it (tool/HaleyFollowUpTest.java).
 */
final class HaleyFollowUp {
    /** Where the numbers are kept (the wake settings' own store on the phone). */
    interface Store {
        float get(String key, float otherwise);
        void put(String key, float value);
    }

    enum Mode { OFF, AUTOMATIC, FIXED, AT_LEAST }

    /** PLAIN after an ordinary reply, WORKING with a card, a picture or a job open. */
    enum Where { PLAIN, WORKING }

    enum Event {
        /** "Haley" again after hearing had closed; the number is ms since her reply ended. */
        CALLED_AGAIN,
        /** A request without her name that she did; the number is ms into the window. */
        DONE,
        /** "Stop listening" as the first words of a window. */
        SENT_AWAY,
        /** Nobody spoke. */
        SILENT
    }

    static final int LEAST_S = 3, LONGEST_S = 20, FIXED_LEAST_S = 3, FIXED_MOST_S = 30;
    /** She listens no longer than this after her name, a touch or her own question. */
    static final long CAP_MS = 180_000;
    /** Said again later than this, her name is a new talk, not a missed follow-up. */
    static final long AGAIN_MS = 15_000;

    private final Store store;

    HaleyFollowUp(Store store) { this.store = store; }

    private static String key(Where w) { return "follow_learned_" + w.name().toLowerCase(Locale.ROOT); }

    private static float start(Where w) { return w == Where.PLAIN ? 5f : 6f; }

    /** Automatic unless the owner chose otherwise (owner, Dec 11: "automatic by default"). */
    Mode mode() {
        // A setting that cannot be read never opens the microphone.
        float m;
        try { m = store.get("follow_mode", Mode.AUTOMATIC.ordinal()); } catch (RuntimeException unreadable) { return Mode.OFF; }
        return m >= 0 && m < Mode.values().length && m == Math.rint(m) ? Mode.values()[(int) m] : Mode.OFF;
    }

    void mode(Mode m) { store.put("follow_mode", m.ordinal()); }

    int seconds() { return Math.max(FIXED_LEAST_S, Math.min(FIXED_MOST_S, Math.round(store.get("follow_seconds", 8)))); }

    void seconds(int s) { store.put("follow_seconds", Math.max(FIXED_LEAST_S, Math.min(FIXED_MOST_S, s))); }

    /** The owner's conditions. Quiet and working are on until switched off; "only while unlocked" is off
     *  until switched on: the lock screen listens the same way (owner, Dec 12). */
    boolean when(String condition) { return store.get("follow_when_" + condition, condition.equals("unlocked") || condition.equals("askFirst") ? 0 : 1) > 0; }

    void when(String condition, boolean on) { store.put("follow_when_" + condition, on ? 1 : 0); }

    /** Which of the lengths goes for now; with a condition switched off it counts as an ordinary reply. */
    Where where(boolean working) { return working && when("working") ? Where.WORKING : Where.PLAIN; }

    float learned(Where w) { return Math.max(LEAST_S, store.get(key(w), start(w))); }

    void forget() { for (Where w : Where.values()) { store.put(key(w), start(w)); store.put(key(w) + "_quiet", 0); } }

    /** How long to listen after a reply, in ms; 0 is not at all. */
    long length(Where w, boolean locked, boolean otherSound, boolean onCall, long sinceNamed) {
        if (onCall || sinceNamed >= CAP_MS) return 0;
        if (locked && when("unlocked")) return 0;
        if (otherSound && when("quiet")) return 0;
        float s = switch (mode()) {
            case OFF -> 0;
            case FIXED -> seconds();
            case AT_LEAST -> Math.max(seconds(), learned(w));
            case AUTOMATIC -> learned(w);
        };
        return Math.min(Math.round(s * 1000f), CAP_MS - sinceNamed);
    }

    /** One thing that happened moves one length. Nothing is learned while it is off. */
    void learn(Where w, Event e, long ms) {
        if (mode() == Mode.OFF) return;
        float now = learned(w), next = now;
        float quiet = 0;
        switch (e) {
            case CALLED_AGAIN -> {
                if (ms < 0 || ms > AGAIN_MS) return;
                next = Math.max(now * 1.3f, ms / 1000f + 2);
                next = Math.max(next, 4);
            }
            case DONE -> next = Math.max(now, ms / 1000f + 3);
            case SENT_AWAY -> next = now * 0.5f;
            case SILENT -> {
                quiet = store.get(key(w) + "_quiet", 0) + 1;
                if (quiet >= 3) { next = Math.max(4, now * 0.9f); quiet = 0; if (now < 4) next = now; }
            }
        }
        store.put(key(w) + "_quiet", quiet);
        store.put(key(w), Math.max(LEAST_S, Math.min(LONGEST_S, next)));
    }

    /** For the settings screen. */
    Map<String, Object> state() {
        return Map.of("mode", mode().name(), "seconds", seconds(),
                "unlocked", when("unlocked"), "quiet", when("quiet"), "working", when("working"), "askFirst", when("askFirst"),
                "plainLearned", (double) learned(Where.PLAIN), "workingLearned", (double) learned(Where.WORKING));
    }
}
