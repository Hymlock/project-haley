package com.local.haley.agent;

import java.io.File;
import java.io.IOException;

/**
 * One store of wake learning: Haley's protected store or the single custom word's store.
 * Its control file (mode, erase epoch, word ID) sits beside the data folder and is written
 * durably before anything else, and read at start before any learned state is opened.
 * Writers, the training job and erase share one lock; a write is accepted only for the epoch
 * it started in, so nothing comes back after a reset, a restart or a killed process. Plain Java.
 */
final class HaleyWakeStore {
    enum Mode { ON, PAUSED, OFF, ERASING }

    /** Deletes tried per call before the erase is left for the next retry. */
    static final int ERASE_TRIES = 3;

    interface DataWork { void run(File data) throws IOException; }

    final String name;
    final File data, control;
    private final Object lock;
    private Mode mode = Mode.ON, after = Mode.ON;
    private long epoch;
    private String word, next;

    HaleyWakeStore(File root, String name, String defaultWord, Object lock) {
        this.name = name;
        this.data = new File(root, name);
        this.control = new File(root, name + ".control");
        this.lock = lock;
        this.word = defaultWord == null ? "" : defaultWord;
        this.next = this.word;
        load();
    }

    private void load() {
        String text = HaleyWakeFiles.read(control);
        if (text == null) {
            // No control file: on by default, unless learned data is already there with no
            // record of its state, which is treated as an unfinished erase.
            if (data.exists()) { mode = Mode.ERASING; after = Mode.ON; }
            return;
        }
        Mode m = null, a = Mode.ON;
        long e = -1;
        String w = null, n = null;
        for (String line : text.split("\n")) {
            int eq = line.indexOf('=');
            if (eq < 0) continue;
            String k = line.substring(0, eq), v = line.substring(eq + 1).trim();
            try {
                switch (k) {
                    case "mode": m = Mode.valueOf(v); break;
                    case "after": a = Mode.valueOf(v); break;
                    case "epoch": e = Long.parseLong(v); break;
                    case "word": w = v; break;
                    case "next": n = v; break;
                    default: break;
                }
            } catch (IllegalArgumentException damaged) {
                m = null;
                break;
            }
        }
        if (m == null || e < 0 || w == null) {
            // A damaged control file never opens learned state: it is erased and starts again.
            mode = Mode.ERASING;
            after = Mode.ON;
            epoch = Math.max(0, e) + 1;
            return;
        }
        mode = m; after = a; epoch = e; word = w; next = n == null ? w : n;
    }

    private void save() throws IOException {
        HaleyWakeFiles.writeDurably(control, "mode=" + mode + "\nafter=" + after + "\nepoch=" + epoch
                + "\nword=" + word + "\nnext=" + next + "\n");
    }

    Mode mode() { synchronized (lock) { return mode; } }
    long epoch() { synchronized (lock) { return epoch; } }
    String wordId() { synchronized (lock) { return word; } }

    /** Finishes an erase a crash or a failure left behind. True when the store is usable. */
    boolean settle() {
        synchronized (lock) { return mode != Mode.ERASING || finishErase(); }
    }

    /** On or Paused (Off and erase go through erase). False while erasing or when it cannot be saved. */
    boolean setMode(Mode wanted) {
        if (wanted != Mode.ON && wanted != Mode.PAUSED) throw new IllegalArgumentException("use erase");
        synchronized (lock) {
            if (mode == Mode.ERASING && !finishErase()) return false;
            Mode before = mode;
            mode = wanted;
            try { save(); return true; }
            catch (IOException failed) { mode = before; return false; }
        }
    }

    /**
     * Marks the store "erasing" durably, moves to a new epoch (so no writer can add to it), then
     * deletes its data, ending in [then] (ON for Reset, OFF for Off) with word [newWord] (null:
     * same word). False when it is not yet confirmed; it stays "erasing" and settle() retries.
     */
    boolean erase(Mode then, String newWord) {
        if (then != Mode.ON && then != Mode.PAUSED && then != Mode.OFF) throw new IllegalArgumentException();
        synchronized (lock) {
            Mode beforeMode = mode, beforeAfter = after;
            long beforeEpoch = epoch;
            String beforeNext = next;
            mode = Mode.ERASING;
            after = then;
            epoch++;
            next = newWord == null ? (beforeMode == Mode.ERASING ? next : word) : newWord;
            try {
                save();
            } catch (IOException notMarked) {
                // Nothing was deleted, so nothing is half gone.
                mode = beforeMode; after = beforeAfter; epoch = beforeEpoch; next = beforeNext;
                return false;
            }
            return finishErase();
        }
    }

    private boolean finishErase() {
        for (int i = 0; i < ERASE_TRIES; i++) {
            if (HaleyWakeFiles.deleteTree(data)) {
                mode = after;
                word = next;
                try { save(); return true; }
                catch (IOException unsaved) { mode = Mode.ERASING; return false; }
            }
        }
        return false;
    }

    /**
     * Runs [work] on the data folder under the shared lock, only while the store is still in
     * [forEpoch] and on (or also paused when [whilePaused]). False when it did not run.
     */
    boolean withData(long forEpoch, boolean whilePaused, DataWork work) {
        synchronized (lock) {
            if (forEpoch != epoch) return false;
            if (mode != Mode.ON && !(whilePaused && mode == Mode.PAUSED)) return false;
            try {
                // Data never exists without its control file (data alone reads as an unfinished erase).
                if (!control.isFile()) save();
                work.run(data);
                return true;
            }
            catch (IOException failed) { return false; }
        }
    }
}
