package com.local.haley.agent;

import android.content.Context;

/**
 * The checker (WAKE-LOOP-DESIGN Part 3): its own copy of the any-phrase spotter, set to the
 * committed wake word, made for one ring and closed again. Never the live detector's instance.
 * Agreement strengthens a label; anything else is unknown. Loaded by name from HaleyWakeParts.
 */
public final class HaleyWakeSpotCheck implements HaleyWakeChecker {
    private final Context app;

    public HaleyWakeSpotCheck(Context context) { app = context.getApplicationContext(); }

    @Override public int check(float[] audio, int length) {
        if (audio == null || length <= 0 || length > audio.length) return HaleyWakeWatcher.CHECKER_ERROR;
        try (HaleyKeywordProbe probe = HaleyKeywordProbe.forBackground(app, new HaleyWakePreference(app).active())) {
            float[] chunk = new float[512];
            // The ring, then half a second of silence so the spotter can finish the word.
            for (int at = 0; at < length + 8000; at += chunk.length) {
                for (int i = 0; i < chunk.length; i++) {
                    float v = at + i < length ? audio[at + i] : 0f;
                    chunk[i] = Float.isFinite(v) ? Math.max(-1f, Math.min(1f, v)) : 0f;
                }
                if (probe.accept(chunk)) return HaleyWakeWatcher.CHECKER_AGREE;
            }
            return HaleyWakeWatcher.CHECKER_NO;
        } catch (java.io.IOException | RuntimeException | LinkageError failed) {
            return HaleyWakeWatcher.CHECKER_ERROR;
        }
    }
}
