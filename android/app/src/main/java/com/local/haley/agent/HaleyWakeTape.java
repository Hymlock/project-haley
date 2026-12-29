package com.local.haley.agent;

import java.util.Arrays;

/**
 * The loop's own short memory of what the wake microphone heard (WAKE-LOOP-DESIGN Part 3: "a
 * 2.5 s in-memory audio ring before each wake, owned by the loop, wiped at handoff"). RAM only,
 * never a file. The audio thread only copies samples in; the checker and the frozen extractor
 * read a copy on the learning worker. Plain Java.
 */
final class HaleyWakeTape {
    private final float[] ring;
    private long written;

    HaleyWakeTape(int samples) { ring = new float[samples]; }

    synchronized void write(float[] pcm, int n) {
        for (int i = Math.max(0, n - ring.length); i < n; i++) ring[(int) ((written + i) % ring.length)] = pcm[i];
        written += n;
    }

    synchronized void write(short[] pcm, int n) {
        for (int i = Math.max(0, n - ring.length); i < n; i++) ring[(int) ((written + i) % ring.length)] = pcm[i] / 32768f;
        written += n;
    }

    /** Samples written since the last wipe. */
    synchronized long written() { return written; }

    /** A copy of the newest [n] samples (fewer when fewer were heard). */
    synchronized float[] last(int n) {
        int have = (int) Math.min(Math.min(n, ring.length), written);
        float[] out = new float[have];
        for (int i = 0; i < have; i++) out[i] = ring[(int) ((written - have + i) % ring.length)];
        return out;
    }

    /** A copy of everything from sample [from] on, or null when some of it is already overwritten or wiped. */
    synchronized float[] since(long from) {
        if (from < 0 || from > written || written - from > ring.length) return null;
        return last((int) (written - from));
    }

    synchronized void wipe() {
        Arrays.fill(ring, 0f);
        written = 0;
    }
}
