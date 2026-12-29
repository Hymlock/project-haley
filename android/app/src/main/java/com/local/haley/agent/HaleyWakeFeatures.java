package com.local.haley.agent;

import java.util.Arrays;

/**
 * A few cheap numbers about what the wake microphone just heard, for the self-training loop.
 * Audio is never kept: each 80 ms step leaves only its detector score, loudness and
 * zero-crossing rate in a short ring (about 6.4 s), and every feature vector is made from those.
 * Plain Java, so it is tested on the PC.
 *
 * Features (HaleyWakeExamples.FEATURES of them), for the step that ends a window:
 * 0 the detector's score; 1 its mean over the last three steps; 2 loudness (log10 mean square);
 * 3 the loudest of the last second over the background before it; 4 zero-crossing rate over
 * the last half second; 5 the share of the last second louder than the background.
 */
final class HaleyWakeFeatures {
    static final int COUNT = HaleyWakeExamples.FEATURES;
    /** 80 ms at 16 kHz, the trained detector's own step. */
    static final int STEP = 1280;
    static final int RING = 80;
    private static final int SECOND = 12, HALF = 6, BACKGROUND = 36;
    private static final float QUIET = -9f;

    private final long[] at = new long[RING];
    private final float[] score = new float[RING], loud = new float[RING], zcr = new float[RING];
    private int head, size;
    private double sumSq;
    private int crossings, filled;
    private float previous, stepScore = Float.NaN;

    /** Adds what the microphone just gave (mono, [-1, 1]) and the detector's latest score (NaN: none). */
    synchronized void add(float[] pcm, int length, float detectorScore, long now) {
        if (Float.isFinite(detectorScore)) {
            stepScore = Float.isNaN(stepScore) ? detectorScore : Math.max(stepScore, detectorScore);
        }
        for (int i = 0; i < length; i++) {
            float s = pcm[i];
            sumSq += (double) s * s;
            if ((s >= 0) != (previous >= 0)) crossings++;
            previous = s;
            if (++filled == STEP) push(now);
        }
    }

    private void push(long now) {
        at[head] = now;
        score[head] = stepScore;
        loud[head] = (float) Math.max(QUIET, Math.log10(sumSq / STEP + 1e-9));
        zcr[head] = crossings / (float) STEP;
        head = (head + 1) % RING;
        if (size < RING) size++;
        sumSq = 0; crossings = 0; filled = 0; stepScore = Float.NaN;
    }

    /** Steps kept now. */
    synchronized int steps() { return size; }

    /** The window ending at the newest step, or null before the first step. */
    synchronized float[] latest() { return size == 0 ? null : vector(size - 1); }

    /**
     * The strongest near miss between [from] and [to] (same clock as add): the step with the
     * highest detector score at or above [floor]. Null when the detector gave no scores there
     * (the any-phrase spotter has none) or none reached the floor.
     */
    synchronized float[] bestBefore(long from, long to, float floor) {
        int best = -1;
        float top = floor;
        for (int k = 0; k < size; k++) {
            int i = index(k);
            if (at[i] < from || at[i] > to) continue;
            float sc = score[i];
            if (Float.isFinite(sc) && sc >= top) { top = sc; best = k; }
        }
        return best < 0 ? null : vector(best);
    }

    synchronized void clear() {
        Arrays.fill(at, 0); Arrays.fill(score, 0); Arrays.fill(loud, 0); Arrays.fill(zcr, 0);
        head = size = 0; sumSq = 0; crossings = filled = 0; previous = 0; stepScore = Float.NaN;
    }

    /** Ring position of the k-th oldest step. */
    private int index(int k) { return (head - size + k + RING) % RING; }

    private float[] vector(int k) {
        int i = index(k);
        float[] x = new float[COUNT];
        x[0] = finite(score[i]);
        float sum = 0; int n = 0;
        for (int j = Math.max(0, k - 2); j <= k; j++) { sum += finite(score[index(j)]); n++; }
        x[1] = sum / n;
        x[2] = loud[i];
        float background = background(k);
        float peak = QUIET;
        int over = 0, recent = 0;
        for (int j = Math.max(0, k - SECOND + 1); j <= k; j++) {
            float l = loud[index(j)];
            peak = Math.max(peak, l);
            if (l > background + 0.5f) over++;
            recent++;
        }
        x[3] = peak - background;
        x[5] = over / (float) recent;
        float z = 0; n = 0;
        for (int j = Math.max(0, k - HALF + 1); j <= k; j++) { z += zcr[index(j)]; n++; }
        x[4] = z / n;
        return x;
    }

    /** Median loudness of the stretch before the last second; the quietest step when there is none. */
    private float background(int k) {
        int end = k - SECOND, start = Math.max(0, end - BACKGROUND + 1);
        if (end < 0) {
            float low = 0;
            for (int j = 0; j <= k; j++) low = Math.min(low, loud[index(j)]);
            return low;
        }
        float[] l = new float[end - start + 1];
        for (int j = start; j <= end; j++) l[j - start] = loud[index(j)];
        Arrays.sort(l);
        return l[l.length / 2];
    }

    private static float finite(float v) { return Float.isFinite(v) ? v : 0f; }
}