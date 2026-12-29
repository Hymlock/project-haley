package com.local.haley.agent;

/**
 * Turns a quiet microphone up before the words are recognised. The call-style microphone, or an
 * owner across the room, can arrive ten times fainter than the recogniser was made for: on the
 * owner's phone (Dec 13) three requests in a row peaked at 0.011 and none was read right.
 *
 * The gain follows the room's own noise, so a noisy or loud microphone is left alone, and it holds
 * still while somebody speaks. Speech that would clip brings it down at once, for that utterance.
 */
final class HaleyMicGain {
    static final float MOST = 6f;
    private static final double ROOM = 0.006;
    private static final float TOP = 0.7f;
    private float gain = 1f;

    /** Between utterances: {@code noise} is the room's level as the microphone gives it. */
    void settle(double noise) { gain = (float) Math.max(1, Math.min(MOST, ROOM / Math.max(noise, 1e-5))); }

    float now() { return gain; }

    /** Wake hands over raw samples. Match the live gain, but measure the
     * input before amplification and never count unclassified audio as speech. */
    double prepareWake(float[] samples, int frameSize) {
        if (frameSize <= 0) throw new IllegalArgumentException("frame size");
        double loudest = 0;
        for (int start = 0; start < samples.length; start += frameSize) {
            int end = Math.min(start + frameSize, samples.length);
            double energy = 0;
            for (int i = start; i < end; i++) energy += (double) samples[i] * samples[i];
            loudest = Math.max(loudest, Math.sqrt(energy / (end - start)));
        }
        raise(samples);
        return loudest;
    }

    /** Raises {@code frame} in place. */
    void raise(float[] frame) {
        float peak = 0f;
        for (float f : frame) peak = Math.max(peak, Math.abs(f));
        if (peak * gain > TOP) gain = Math.max(1f, TOP / peak);
        if (gain == 1f) return;
        for (int i = 0; i < frame.length; i++) frame[i] *= gain;
    }
}
