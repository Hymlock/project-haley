package com.local.haley.agent;

import android.content.Context;

/**
 * The frozen feature extractor (WAKE-LOOP-DESIGN Part 2 item 2): the front end of the "Haley"
 * model built into the app, pinned by that file's hash and never patched. A clip is run through
 * it as a stream from its warm start; the features are the mean and the highest value of its
 * 15 context embeddings (the last 1.2 s) at the last frame: 192 numbers. The bundled set
 * (HaleyWakeBundle) was made on the PC by the same steps and names the same hash. Runs on the
 * CPU, on learning's own threads only, and keeps nothing. Loaded by name from HaleyWakeParts.
 */
public final class HaleyWakeFrontEnd implements HaleyWakeExtractor {
    static final int VERSION = 1;
    private final HaleyTrainedWake model;

    public HaleyWakeFrontEnd(Context context) {
        model = HaleyTrainedWake.bundled(context.getApplicationContext());
        if (model == null) throw new IllegalStateException("no built-in wake model");
    }

    @Override public int version() { return VERSION; }
    @Override public int dimensions() { return HaleyTrainedWake.FEATURES; }
    @Override public String modelHash() { return model.identity.modelHash(); }

    private float last = Float.NaN;

    /** The model's own score at the last frame of the clip last given to features(). */
    @Override public synchronized float score() { return last; }

    @Override public synchronized float[] features(float[] audio, int length) {
        last = Float.NaN;
        if (audio == null || length <= 0 || length > audio.length) return null;
        try {
            model.rearm();
            model.judge((score, heard) -> { last = score; return false; });
            // Whole frames only: the end of the clip is padded with silence to the next frame.
            int whole = (length + HaleyTrainedWake.STEP - 1) / HaleyTrainedWake.STEP * HaleyTrainedWake.STEP;
            float[] padded = new float[whole];
            System.arraycopy(audio, 0, padded, 0, length);
            for (int at = 0; at < whole; at += HaleyTrainedWake.STEP) {
                model.accept(java.util.Arrays.copyOfRange(padded, at, at + HaleyTrainedWake.STEP));
            }
            java.util.Arrays.fill(padded, 0f);
            return model.needsFallback() ? null : model.features();
        } catch (RuntimeException | LinkageError failed) {
            return null;
        } finally {
            model.judge(null);
        }
    }

    @Override public synchronized void restart() { model.rearm(); }

    @Override public synchronized boolean stream(float[] audio, int length, Frames out) {
        if (audio == null || length <= 0 || model.needsFallback()) return false;
        try {
            model.judge((score, heard) -> { out.frame(model.features()); return false; });
            model.accept(length == audio.length ? audio : java.util.Arrays.copyOf(audio, length));
            return !model.needsFallback();
        } catch (RuntimeException | LinkageError failed) {
            return false;
        } finally {
            model.judge(null);
        }
    }

    @Override public synchronized void close() { model.close(); }
}
