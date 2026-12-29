package com.local.haley.agent;

/**
 * Kokoro's audio made ready for the wake extractor (WAKE-LOOP-DESIGN Part 2 item 3): Kokoro
 * speaks at 24 kHz, the extractor hears 16 kHz mono. A windowed-sinc low-pass resampler (no
 * aliasing from above the new Nyquist), then one steady level, as Haley's own replies get.
 * Nothing is kept. Plain Java, so it is tested on the PC.
 */
final class HaleyWakeKokoroAudio {
    static final int RATE = 16000;
    static final float PEAK = 0.9f;
    /** Zero crossings of the sinc on each side. */
    static final int HALF = 16;

    private HaleyWakeKokoroAudio() { }

    /** [samples] at [rate] as 16 kHz mono at a steady level; null when empty, silent, damaged or at an odd rate. */
    static float[] toWake(float[] samples, int rate) {
        if (samples == null || samples.length == 0 || rate < 8000 || rate > 48000) return null;
        for (float s : samples) if (!Float.isFinite(s)) return null;
        float[] out = rate == RATE ? samples.clone() : resample(samples, rate, RATE);
        float peak = 0f;
        for (float s : out) peak = Math.max(peak, Math.abs(s));
        if (peak < 1e-4f || out.length == 0) return null;
        float gain = PEAK / peak;
        for (int i = 0; i < out.length; i++) out[i] *= gain;
        return out;
    }

    /** Band-limited resampling from [from] Hz to [to] Hz (Hann-windowed sinc, cutoff just below the lower Nyquist). */
    static float[] resample(float[] in, int from, int to) {
        int n = (int) ((long) in.length * to / from);
        double step = (double) from / to;
        double cutoff = Math.min(1.0, (double) to / from) * 0.95;
        double width = HALF / cutoff;
        float[] out = new float[n];
        for (int i = 0; i < n; i++) {
            double t = i * step;
            int lo = Math.max(0, (int) Math.ceil(t - width)), hi = Math.min(in.length - 1, (int) Math.floor(t + width));
            double sum = 0;
            for (int k = lo; k <= hi; k++) {
                double d = k - t, x = d * cutoff;
                double sinc = x == 0 ? 1 : Math.sin(Math.PI * x) / (Math.PI * x);
                double window = 0.5 + 0.5 * Math.cos(Math.PI * d / width);
                sum += in[k] * cutoff * sinc * window;
            }
            out[i] = (float) sum;
        }
        return out;
    }
}
