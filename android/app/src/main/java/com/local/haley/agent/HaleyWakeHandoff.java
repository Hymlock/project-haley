package com.local.haley.agent;

import android.os.SystemClock;

import java.util.Arrays;
import java.util.function.BooleanSupplier;

/**
 * Same-breath wake: the words spoken right after "Haley" are captured by the wake recorder
 * and handed once to the conversation recognizer, so "Haley, open my workbook" works without
 * a pause. The audio stays in memory, is used once, and expires after 15 seconds.
 */
final class HaleyWakeHandoff {
    private static float[] audio;
    private static long at;
    /** True while the wake recorder is still catching the command. */
    static volatile boolean capturing;
    /** Set by the conversation just before it opens its own recorder. */
    static volatile boolean wanted;

    private static String text;
    private static long textAt;

    private HaleyWakeHandoff() {}

    /** A request heard over another app that needs Haley's own tools; Haley takes it on opening. */
    static synchronized void putText(String said) { text = said; textAt = SystemClock.elapsedRealtime(); }
    static synchronized String takeText() {
        String said = text;
        text = null;
        return said != null && SystemClock.elapsedRealtime() - textAt < 60_000 ? said : null;
    }

    static synchronized boolean begin(BooleanSupplier active) {
        if (!active.getAsBoolean()) return false;
        wanted = false;
        capturing = true;
        return true;
    }

    /** Buffer and recorder cross the same fence as the wake request. */
    static synchronized boolean publish(android.media.AudioRecord record, long samples,
                                        float[] pcm, int count, BooleanSupplier active) {
        if (!active.getAsBoolean() || !capturing) return false;
        if (audio != null) Arrays.fill(audio, 0f);
        audio = Arrays.copyOf(pcm, count);
        at = SystemClock.elapsedRealtime();
        if (!adopting || !wanted) return false;
        live = record;
        liveSamples = samples;
        return true;
    }

    /** End an unclaimed background wake capture; an active conversation is separate. */
    static void discardAudio() {
        android.media.AudioRecord stale;
        synchronized (HaleyWakeHandoff.class) {
            wanted = true;
            capturing = false;
            adopting = false;
            if (audio != null) Arrays.fill(audio, 0f);
            audio = null;
            stale = live;
            live = null;
        }
        if (stale != null) {
            try { stale.stop(); } catch (RuntimeException ignored) {}
            try { stale.release(); } catch (RuntimeException ignored) {}
            HaleyMicLease.recorderClosed();
        }
    }

    static synchronized float[] take() {
        float[] pcm = audio;
        audio = null;
        if (pcm != null && SystemClock.elapsedRealtime() - at > 15_000) {
            Arrays.fill(pcm, 0f);
            return null;
        }
        return pcm;
    }

    private static boolean adopting;
    private static android.media.AudioRecord live;
    /** How much the handed-over recorder had already read. */
    static volatile long liveSamples;

    /**
     * The wake recorder itself, still recording, where the conversation wants the same plain
     * microphone: closing one and opening another loses the first word said after her name.
     * Null when there was none to take; the wake capture has ended either way.
     */
    static android.media.AudioRecord adopt() {
        synchronized (HaleyWakeHandoff.class) {
            if (!capturing) return null;
            adopting = true;
        }
        claim();
        synchronized (HaleyWakeHandoff.class) {
            adopting = false;
            android.media.AudioRecord record = live;
            live = null;
            return record;
        }
    }


    /** Called by the conversation before it records: ends the wake capture (at most half a second). */
    static void claim() {
        if (!capturing) return;
        wanted = true;
        for (int i = 0; capturing && i < 25; i++) SystemClock.sleep(20);
    }
}
