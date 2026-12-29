package com.local.haley.agent.reader;

import java.util.HashMap;
import java.util.Map;

/**
 * Speech made ahead of the reader: while one piece plays, the next few are already being
 * synthesised, so a long book never stops to think between pieces. Pure Java (the PC check
 * drives it with a fake voice). One worker thread calls {@link #work()}; the player calls
 * {@link #take}. A jump or a speed change throws away what no longer fits.
 */
public final class ReadAhead {
    /** Spoken audio for one piece. */
    public static final class Speech {
        public final int index;
        public final float speed;
        public final short[] pcm;
        public final int rate;
        public Speech(int index, float speed, short[] pcm, int rate) {
            this.index = index; this.speed = speed; this.pcm = pcm; this.rate = rate;
        }
    }

    /** Makes the audio for piece [index]; null when it can't (that piece is skipped). */
    public interface Synth { Speech make(int index, float speed); }

    private final int depth;
    private final int count;
    private final Synth synth;
    private final Map<Integer, Speech> ready = new HashMap<>();
    private int position;
    private float speed;
    private int generation;
    private boolean closed;
    private final java.util.Set<Integer> failed = new java.util.HashSet<>();

    public ReadAhead(int count, int depth, float speed, Synth synth) {
        this.count = count; this.depth = Math.max(1, depth); this.speed = speed; this.synth = synth;
    }

    /** The player moved to [index] (or jumped there). */
    public synchronized void seek(int index) {
        position = Math.max(0, Math.min(count, index));
        ready.keySet().removeIf(i -> i < position || i >= position + depth);
        notifyAll();
    }

    /** New speed: everything made at the old speed is dropped. */
    public synchronized void speed(float s) {
        if (s == speed) return;
        speed = s;
        invalidateVoice();
    }

    /** A new selected voice cannot inherit buffered speech or failures from the old one. */
    public synchronized void invalidateVoice() {
        generation++;
        ready.clear();
        failed.clear();
        notifyAll();
    }

    public synchronized float speed() { return speed; }
    public synchronized int position() { return position; }
    public synchronized int readyCount() { return ready.size(); }
    public synchronized boolean isReady(int index) { return ready.containsKey(index); }

    public synchronized void close() { closed = true; ready.clear(); notifyAll(); }

    /** The next piece the worker should make, or -1 when the window is full. */
    private synchronized int next() {
        for (int i = position; i < Math.min(count, position + depth); i++)
            if (!ready.containsKey(i) && !failed.contains(i)) return i;
        return -1;
    }

    /**
     * Worker loop body: makes one piece if one is missing, otherwise waits until the player
     * moves on. Returns false once closed.
     */
    public boolean work() throws InterruptedException {
        int index;
        float s;
        int gen;
        synchronized (this) {
            while (!closed && next() < 0) wait();
            if (closed) return false;
            index = next();
            s = speed;
            gen = generation;
        }
        Speech made = synth.make(index, s);
        synchronized (this) {
            if (closed) return false;
            if (gen != generation) return true;
            if (made == null) failed.add(index);
            else if (gen == generation && index >= position && index < position + depth) ready.put(index, made);
            notifyAll();
        }
        return true;
    }

    /** The audio for [index], waiting up to [waitMs]; null if not ready (or that piece failed). */
    public synchronized Speech take(int index, long waitMs) throws InterruptedException {
        long end = System.currentTimeMillis() + waitMs;
        while (!closed && !ready.containsKey(index) && !failed.contains(index)) {
            long left = end - System.currentTimeMillis();
            if (left <= 0) return null;
            wait(left);
        }
        return ready.get(index);
    }

    public synchronized boolean failedAt(int index) { return failed.contains(index); }
}
