package com.local.haley.agent;

import java.io.File;
import java.io.IOException;

/**
 * When the wake loop may train, and a runner that trains in short slices. Training runs only in
 * real downtime: screen off, phone not in use, the wake panel closed, no picture, song,
 * document or other long job, and the model slot free; charging preferred, on battery only
 * above half charge. The first head for a new word waits for charging. The runner checks before
 * every slice, saves its cursor after each one and stops at once (saving where it was) when
 * downtime ends; it resumes later from that cursor. Plain Java.
 */
final class HaleyWakeDowntime {
    static final int BATTERY_FLOOR = 50;
    static final String JOURNAL = "job.cursor";

    private HaleyWakeDowntime() { }

    static final class Conditions {
        final boolean screenOn, inUse, panelOpen, longJob, slotBusy, charging;
        final int battery;
        Conditions(boolean screenOn, boolean inUse, boolean panelOpen, boolean longJob, boolean slotBusy,
                   boolean charging, int battery) {
            this.screenOn = screenOn; this.inUse = inUse; this.panelOpen = panelOpen; this.longJob = longJob;
            this.slotBusy = slotBusy; this.charging = charging; this.battery = battery;
        }
    }

    /** Null when training may run now; otherwise why not. */
    static String blocked(Conditions c, boolean firstHead) {
        if (c == null) return "unknown";
        if (c.screenOn) return "screen on";
        if (c.inUse) return "phone in use";
        if (c.panelOpen) return "wake panel open";
        if (c.longJob) return "long job running";
        if (c.slotBusy) return "model slot busy";
        if (firstHead) return c.charging ? null : "first training waits for charging";
        if (c.charging) return null;
        return c.battery > BATTERY_FLOOR ? null : "battery at or below half";
    }

    interface Gate { Conditions now(); }

    interface Job {
        /** Does one short slice from [cursor] and returns the next cursor, or -1 when finished. */
        long slice(long cursor) throws Exception;
    }

    enum Result { DONE, STOPPED, ERASED, FAILED }

    /** Runs [job] for [store] in [epoch] until it finishes, downtime ends, or the store is erased or paused. */
    static Result run(Job job, Gate gate, boolean firstHead, HaleyWakeStore store, long epoch) {
        final long[] cursor = {0};
        boolean readable = store.withData(epoch, false, data -> cursor[0] = readCursor(new File(data, JOURNAL)));
        if (!readable) return store.epoch() == epoch ? Result.STOPPED : Result.ERASED;
        while (true) {
            if (store.epoch() != epoch) return Result.ERASED;
            if (store.mode() != HaleyWakeStore.Mode.ON || blocked(gate.now(), firstHead) != null) {
                return save(store, epoch, cursor[0]) ? Result.STOPPED : Result.ERASED;
            }
            long next;
            try {
                next = job.slice(cursor[0]);
            } catch (Exception failed) {
                save(store, epoch, cursor[0]);
                return Result.FAILED;
            }
            if (next < 0) {
                boolean done = store.withData(epoch, true, data -> {
                    File f = new File(data, JOURNAL);
                    if (f.exists() && !f.delete()) throw new IOException("journal kept");
                });
                return done ? Result.DONE : Result.ERASED;
            }
            cursor[0] = next;
            if (!save(store, epoch, next)) return Result.ERASED;
        }
    }

    private static boolean save(HaleyWakeStore store, long epoch, long cursor) {
        return store.withData(epoch, true, data -> HaleyWakeFiles.writeDurably(new File(data, JOURNAL), Long.toString(cursor)));
    }

    static long readCursor(File journal) {
        String text = HaleyWakeFiles.read(journal);
        if (text == null) return 0;
        try { return Math.max(0, Long.parseLong(text.trim())); }
        catch (NumberFormatException damaged) { return 0; }
    }
}
