package com.local.haley.agent;

/**
 * How a wake clip is packed before it is sealed: lossless, so the microphone's 16-bit samples
 * come back exactly and the detector gives the same score and features from a kept clip as it
 * did live. (A 4-bit packing was tried first: a quarter of the size, but it moved 25 of 634
 * real clips to the other side of the detector's line, so it is not used.) Each block of
 * samples is predicted from the ones before it (the four fixed predictors FLAC also uses) and
 * what is left over is written with a Rice code. Plain Java.
 */
final class HaleyWakeClipCodec {
    static final int RATE = 16000, BLOCK = 2048, MAX_SAMPLES = RATE * 10;

    private HaleyWakeClipCodec() { }

    private static final class Bits {
        byte[] out = new byte[4096];
        int count;
        void put(long value, int bits) {
            for (int i = bits - 1; i >= 0; i--) {
                if (count >> 3 == out.length) out = java.util.Arrays.copyOf(out, out.length * 2);
                if ((value >> i & 1) != 0) out[count >> 3] |= (byte) (0x80 >> (count & 7));
                count++;
            }
        }
        byte[] bytes() { return java.util.Arrays.copyOf(out, (count + 7) >> 3); }
    }

    private static int pcm16(float v) {
        if (!Float.isFinite(v)) return 0;
        return Math.max(-32768, Math.min(32767, Math.round(v * 32768f)));
    }

    /** What is left of sample [i] after predictor [order] (0: nothing predicted, to 3). */
    private static int left(int[] s, int i, int order) {
        int a = i > 0 ? s[i - 1] : 0, b = i > 1 ? s[i - 2] : 0, c = i > 2 ? s[i - 3] : 0;
        switch (order) {
            case 1: return s[i] - a;
            case 2: return s[i] - 2 * a + b;
            case 3: return s[i] - 3 * a + 3 * b - c;
            default: return s[i];
        }
    }

    private static int back(int[] s, int i, int order, int left) {
        int a = i > 0 ? s[i - 1] : 0, b = i > 1 ? s[i - 2] : 0, c = i > 2 ? s[i - 3] : 0;
        switch (order) {
            case 1: return left + a;
            case 2: return left + 2 * a - b;
            case 3: return left + 3 * a - 3 * b + c;
            default: return left;
        }
    }

    /** [n] samples in [-1, 1] (16-bit steps) packed without loss. */
    static byte[] pack(float[] pcm, int n) {
        if (pcm == null || n <= 0 || n > pcm.length || n > MAX_SAMPLES) return new byte[0];
        int[] s = new int[n];
        for (int i = 0; i < n; i++) s[i] = pcm16(pcm[i]);
        Bits bits = new Bits();
        bits.put(n, 32);
        for (int from = 0; from < n; from += BLOCK) {
            int to = Math.min(n, from + BLOCK), bestOrder = 0, bestK = 0;
            long best = Long.MAX_VALUE;
            for (int order = 0; order < 4; order++) {
                long sum = 0;
                for (int i = from; i < to; i++) { int r = left(s, i, order); sum += (long) (r << 1 ^ r >> 31) & 0xffffffffL; }
                for (int k = 0; k < 18; k++) {
                    // An estimate is enough to choose: k low bits each, plus the unary part.
                    long size = (long) (to - from) * (k + 1) + (sum >> k);
                    if (size < best) { best = size; bestOrder = order; bestK = k; }
                }
            }
            bits.put(bestOrder, 2);
            bits.put(bestK, 5);
            for (int i = from; i < to; i++) {
                int r = left(s, i, bestOrder);
                long u = (long) (r << 1 ^ r >> 31) & 0xffffffffL;
                long high = u >> bestK;
                // A very long run is written plainly instead (never in ordinary sound).
                if (high > 40) { bits.put((1L << 41) - 1, 41); bits.put(0, 1); bits.put(u, 32); continue; }
                bits.put((1L << high) - 1, (int) high);
                bits.put(0, 1);
                bits.put(u & ((1L << bestK) - 1), bestK);
            }
        }
        return bits.bytes();
    }

    /** The sound back exactly, or null when the bytes are not a packed clip. */
    static float[] unpack(byte[] packed) {
        if (packed == null || packed.length < 5) return null;
        final int[] at = {0};
        final long total = (long) packed.length * 8;
        java.util.function.IntFunction<Long> take = bitsWanted -> {
            long v = 0;
            for (int i = 0; i < bitsWanted; i++) {
                if (at[0] >= total) throw new IllegalArgumentException("short");
                v = v << 1 | (packed[at[0] >> 3] >> (7 - (at[0] & 7)) & 1);
                at[0]++;
            }
            return v;
        };
        try {
            long n = take.apply(32);
            if (n <= 0 || n > MAX_SAMPLES) return null;
            int[] s = new int[(int) n];
            for (int from = 0; from < n; from += BLOCK) {
                int to = (int) Math.min(n, from + BLOCK), order = (int) (long) take.apply(2), k = (int) (long) take.apply(5);
                if (k > 17) return null;
                for (int i = from; i < to; i++) {
                    long high = 0;
                    while (take.apply(1) == 1) if (++high > 41) return null;
                    long u = high == 41 ? take.apply(32) : high << k | take.apply(k);
                    int r = (int) (u >>> 1) ^ -(int) (u & 1);
                    s[i] = back(s, i, order, r);
                    if (s[i] < -32768 || s[i] > 32767) return null;
                }
            }
            float[] out = new float[(int) n];
            for (int i = 0; i < n; i++) out[i] = s[i] / 32768f;
            return out;
        } catch (IllegalArgumentException damaged) {
            return null;
        }
    }
}
