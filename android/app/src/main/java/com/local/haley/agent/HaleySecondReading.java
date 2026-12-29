package com.local.haley.agent;

import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.function.Consumer;

/**
 * What the second listener makes of one thing said. The quick recogniser sometimes drops or
 * bends the first word ("pictures" for "dock pictures", "exitable screen" for "exit full screen",
 * owner's phone, Dec 12) while the other model, given the same sound, has it right. Words that fit
 * nothing are read again here before she treats them as talk.
 *
 * One of these belongs to one utterance and travels with its transcript, as a number. Two requests
 * that sound the same never share one, and a late answer reaches only its own.
 * Kept in memory only, for the last few utterances.
 */
public final class HaleySecondReading {
    private static final int KEPT = 4;
    private static final LinkedHashMap<Long, HaleySecondReading> open = new LinkedHashMap<>();
    private static long last;

    public final long id;
    private final String first;
    private String second;
    private boolean done;
    private Consumer<String> waiting;

    private HaleySecondReading(long id, String heard) { this.id = id; first = plain(heard); }

    static String plain(String s) {
        return s == null ? "" : s.toLowerCase(Locale.ROOT).replace("'", "").replace("\u2019", "").replaceAll("[^a-z0-9 ]", " ").replaceAll("\\s+", " ").trim();
    }

    /** The second listener begins on the sound the quick one read as [heard]. */
    public static HaleySecondReading begin(String heard) {
        synchronized (open) {
            HaleySecondReading one = new HaleySecondReading(++last, heard);
            open.put(one.id, one);
            while (open.size() > KEPT) open.remove(open.keySet().iterator().next());
            return one;
        }
    }

    /** The reading that came with a transcript, once; null for none. */
    static HaleySecondReading take(String id) {
        try {
            synchronized (open) { return open.remove(Long.parseLong(id)); }
        } catch (NumberFormatException none) { return null; }
    }

    /** Its words, or null when it made nothing of it. */
    public void end(String said) {
        Consumer<String> tell;
        String other;
        synchronized (this) {
            if (done) return;
            second = said;
            done = true;
            tell = waiting;
            waiting = null;
            other = different();
        }
        if (tell != null) tell.accept(other);
    }

    private synchronized String different() {
        return second == null || second.isBlank() || plain(second).equals(first) ? null : second.trim();
    }

    /** Whether there is, or soon will be, another reading of [said], the words this came with. */
    synchronized boolean of(String said) { return first.equals(plain(said)) && (!done || different() != null); }

    /** Hands over the other reading when it says something else, or null. [then] may run on any thread, once. */
    void ask(Consumer<String> then) {
        String other;
        synchronized (this) {
            if (!done) { waiting = then; return; }
            other = different();
        }
        then.accept(other);
    }

    /** Nobody waits for this one any longer. */
    synchronized void enough() { waiting = null; }
}
