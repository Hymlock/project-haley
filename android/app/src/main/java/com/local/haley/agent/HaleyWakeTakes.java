package com.local.haley.agent;

import android.Manifest;
import android.app.KeyguardManager;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.MediaRecorder;
import android.os.PowerManager;
import android.os.SystemClock;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * The owner's 3 to 5 takes of a new custom wake word, from the Training subsection
 * (WAKE-LOOP-DESIGN Part 2 item 3: "the most valuable samples"). Each take is one explicit tap.
 * The take takes the microphone from background wake through HaleyMicLease, the way the wake
 * trial does, records up to 3 seconds and gives it back. HaleyWakeWiring.checkTake then checks
 * and trims it. Takes stay in memory only. Save turns them into features with the frozen
 * extractor (HaleyWakeStarter.ownerTakes) and drops the audio. Leaving the screen clears them.
 * No audio is ever written.
 */
final class HaleyWakeTakes {
    static final int RATE = 16000;
    static final long LISTEN_MS = 3000;
    private static final float[][] slots = new float[HaleyWakeStarter.MAX_TAKES][];
    private static volatile boolean recording;

    private HaleyWakeTakes() { }

    /** Which of the 5 slots hold a take. */
    static synchronized List<Boolean> slots() {
        List<Boolean> out = new ArrayList<>();
        for (float[] s : slots) out.add(s != null);
        return out;
    }

    private static boolean permitted(Context c) {
        KeyguardManager guard = c.getSystemService(KeyguardManager.class);
        PowerManager power = c.getSystemService(PowerManager.class);
        return c.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                && guard != null && !guard.isKeyguardLocked() && !guard.isDeviceLocked()
                && power != null && power.isInteractive();
    }

    /**
     * Records take [slot] (0 to 4) after an explicit tap. Replaces what was there. Returns "ok"
     * or what to tell the owner: "not allowed", "mic busy", "microphone failed", "busy", or a
     * HaleyWakeWiring.checkTake problem.
     */
    static String record(Context c, int slot) {
        if (slot < 0 || slot >= slots.length) return "failed";
        if (!permitted(c)) return "not allowed";
        synchronized (HaleyWakeTakes.class) {
            if (recording) return "busy";
            recording = true;
        }
        final Object lease = new Object();
        float[] pcm = new float[(int) (RATE * LISTEN_MS / 1000)];
        int n;
        try {
            if (!HaleyMicLease.acquire(lease)) return "mic busy";
            try { n = listen(c, pcm); }
            finally { HaleyMicLease.release(lease); }
        } finally {
            recording = false;
        }
        if (n < 0) return "microphone failed";
        HaleyWakeWiring.Take take = HaleyWakeWiring.checkTake(pcm, n);
        Arrays.fill(pcm, 0f);
        if (take.problem != null) return take.problem;
        synchronized (HaleyWakeTakes.class) {
            if (slots[slot] != null) Arrays.fill(slots[slot], 0f);
            slots[slot] = take.audio;
        }
        return "ok";
    }

    private static int listen(Context c, float[] pcm) {
        int min = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
        if (min <= 0) return -1;
        AudioRecord record;
        try {
            record = new AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE,
                    AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, Math.max(8192, min));
        } catch (RuntimeException failed) {
            return -1;
        }
        short[] input = new short[512];
        int n = 0;
        try {
            if (record.getState() != AudioRecord.STATE_INITIALIZED) return -1;
            HaleyOtherListener.ours(record.getAudioSessionId());
            record.startRecording();
            if (record.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) return -1;
            long end = SystemClock.elapsedRealtime() + LISTEN_MS + 500;
            while (n < pcm.length && permitted(c) && SystemClock.elapsedRealtime() < end) {
                int got = record.read(input, 0, Math.min(input.length, pcm.length - n), AudioRecord.READ_NON_BLOCKING);
                if (got < 0) return -1;
                if (got == 0) { SystemClock.sleep(12); continue; }
                for (int i = 0; i < got; i++) pcm[n + i] = input[i] / 32768f;
                n += got;
            }
            return permitted(c) ? n : -1;
        } catch (RuntimeException failed) {
            return -1;
        } finally {
            try {
                if (record.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) record.stop();
            } catch (RuntimeException ignored) {
                // released below either way
            }
            record.release();
            Arrays.fill(input, (short) 0);
        }
    }

    /**
     * Keeps the takes as the word's owner takes (features only) and drops the audio. Returns
     * "saved", "need 3 takes", "not a custom word", "waiting for the feature extractor" (the takes
     * stay in memory until this screen closes), or "failed".
     */
    static String save(Context c) {
        List<float[]> takes = new ArrayList<>();
        synchronized (HaleyWakeTakes.class) {
            for (float[] s : slots) if (s != null) takes.add(s);
        }
        if (takes.size() < HaleyWakeStarter.MIN_TAKES) return "need 3 takes";
        HaleyWakeLoop loop = HaleyWakeLearning.loop(c);
        HaleyWakeStore store = loop.custom;
        HaleyWakeStarter starter = new HaleyWakeStarter(store, store.epoch(), loop.budget);
        String phrase = HaleyWakeLearning.committedPhrase(c);
        if (!starter.isWord(phrase)) return "not a custom word";
        HaleyWakeExtractor extractor = HaleyWakeParts.extractor(c);
        if (extractor == null) return "waiting for the feature extractor";
        boolean kept;
        // Each take is also put to the checker, so the word's first head can be compared with the spotter on it.
        starter.checker = HaleyWakeParts.checker(c);
        try { kept = starter.ownerTakes(phrase, takes, extractor); }
        catch (RuntimeException failed) { kept = false; }
        finally { extractor.close(); }
        if (!kept) return "failed";
        clear();
        return "saved";
    }

    /** Drops every take (the screen closed, or the owner starts over). */
    static synchronized void clear() {
        for (int i = 0; i < slots.length; i++) {
            if (slots[i] != null) Arrays.fill(slots[i], 0f);
            slots[i] = null;
        }
    }
}
