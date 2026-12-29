package com.local.haley.agent;

/**
 * Hears Haley's own voice as she sends it to the speaker, with the same wake detector the
 * microphone has. When her own words sound like the wake phrase here, the microphone hearing it a
 * moment later was her and not the owner. One thread only (the one that plays her voice).
 */
final class HaleyOwnEar implements AutoCloseable {
    private static final int RATE = 16000, FRAME = 512;
    private final HaleyBackgroundWakeService.Detector detector;
    private final float[] frame = new float[FRAME];
    private int filled;
    private double at;

    HaleyOwnEar(HaleyBackgroundWakeService.Detector detector) { this.detector = detector; }

    /** A new reply: nothing of the last one is left over. */
    void begin() { filled = 0; at = 0; detector.rearm(); }

    /** [count] samples of her voice from [from], at [rate]; true when they sound like the wake phrase. */
    boolean hear(short[] pcm, int from, int count, int rate) {
        boolean hit = false;
        double step = (double) rate / RATE;
        for (; from + at < from + count; at += step) {
            int i = from + (int) at;
            float part = (float) (at - (int) at);
            float next = i + 1 < pcm.length ? pcm[i + 1] : pcm[i];
            frame[filled++] = (pcm[i] * (1 - part) + next * part) / 32768f;
            if (filled < FRAME) continue;
            filled = 0;
            if (detector.accept(frame.clone())) { hit = true; detector.rearm(); }
        }
        at -= count;
        return hit;
    }

    @Override public void close() { detector.close(); }
}
