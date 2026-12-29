package com.local.haley.agent;

/**
 * Process-local exclusion, held until the previous recorder has actually closed. The one
 * exception is the background wake's short hand-off capture: once the phrase is heard it marks
 * its lease yieldable, so the conversation can take the microphone while the wake recorder keeps
 * catching the command spoken in the same breath (see HaleyWakeHandoff).
 */
public final class HaleyMicLease {
    private static Object owner;
    private static boolean yieldable;
    private static int open, closed;
    private HaleyMicLease() {}
    /**
     * Haley's own recorders, from before they are made until they are released. On some phones
     * (moto g play 2023) a recorder made while another still exists runs but hears only hiss, so
     * they take strict turns: {@link #awaitClosed} before making one. Where a turn could not be
     * waited for, the wake listener opens again when {@link #recordersClosed} moves.
     */
    public static synchronized void recorderOpening() { open++; }
    public static synchronized void recorderClosed() { if (open > 0) open--; closed++; HaleyMicLease.class.notifyAll(); }
    static synchronized int recordersClosed() { return closed; }
    public static synchronized boolean awaitClosed(long ms) {
        final long until = System.nanoTime() + ms * 1_000_000L;
        while (open > 0) {
            long left = (until - System.nanoTime()) / 1_000_000L;
            if (left <= 0) return false;
            try { HaleyMicLease.class.wait(left); }
            catch (InterruptedException stop) { Thread.currentThread().interrupt(); return false; }
        }
        return true;
    }
    public static synchronized boolean busy() { return owner != null && !yieldable; }
    static synchronized boolean acquire(Object next) {
        if (owner != null && !yieldable) return false;
        owner = next;
        yieldable = false;
        return true;
    }
    /** Whether {@code current} still holds the microphone (a yieldable owner can be taken over). */
    static synchronized boolean holds(Object current) { return owner == current; }
    static synchronized void markYieldable(Object current) {
        if (owner == current) yieldable = true;
    }
    static synchronized void release(Object previous) {
        if (owner == previous) { owner = null; yieldable = false; }
    }
}
