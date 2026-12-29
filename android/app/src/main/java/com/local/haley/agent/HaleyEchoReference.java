package com.local.haley.agent;

/**
 * What the phone is playing, kept for a few seconds on the same clock as the microphone, so the
 * echo canceller can be given the sound that left the phone at the moment it is heard again.
 *
 * <p>Nothing here knows about a speaker, a headset or a car. Every output adds its own delay (a
 * few tens of milliseconds for the phone's speaker, up to a second or two for a Bluetooth radio),
 * and WebRTC's canceller only searches about half a second. {@link Delay} measures the whole
 * delay from the sound itself (GCC-PHAT, the usual generalised cross-correlation), and the
 * reference is handed over that much later.
 */
final class HaleyEchoReference {
    static final int RATE = 16_000;
    private static final int KEEP = RATE * 12;
    private static final long NS = 1_000_000_000L / RATE;

    private final short[] ring = new short[KEEP];
    private long written;      // samples ever written
    private long zeroNs;       // when sample 0 would have been written
    private long soundUntil;   // sample index of the last audible sample
    private boolean started;

    /** The capture (re)started: its clock is found afresh, and old sound is gone. */
    synchronized void restart() {
        started = false;
        java.util.Arrays.fill(ring, (short) 0);
    }

    /** Nothing more comes: what was kept is wiped and nobody waits for it. */
    synchronized void stop() {
        restart();
        soundUntil = written - KEEP;
        notifyAll();
    }

    /** [count] samples that had all arrived by [nowNs]. */
    synchronized void write(short[] pcm, int count, long nowNs) {
        long zero = nowNs - (written + count) * NS;
        if (!started) {
            zeroNs = zero;
            soundUntil = written - KEEP;
            started = true;
        } else if (zero < zeroNs || zero - zeroNs > 400_000_000L) {
            // A read can only arrive late, never early, so the earliest arrival is the true clock.
            zeroNs = zero;
        } else {
            // Let forward very slowly, for two clocks that drift apart.
            zeroNs += Math.min(zero - zeroNs, count * NS / 20_000);
        }
        for (int i = 0; i < count; i++) {
            ring[(int) ((written + i) % KEEP)] = pcm[i];
            if (pcm[i] > 40 || pcm[i] < -40) soundUntil = written + i;
        }
        written += count;
        notifyAll();
    }

    /** Something could be heard in the last [ms]. False for silence and for apps that refuse capture. */
    synchronized boolean audible(int ms) { return started && written - soundUntil < (long) ms * RATE / 1000; }

    synchronized long indexAt(long ns) { return Math.floorDiv(ns - zeroNs, NS); }

    /** Copies from [index]; waits up to [waitMs] for sound not captured yet. False: silence instead. */
    synchronized boolean read(long index, short[] out, int count, int waitMs) {
        long until = System.nanoTime() + waitMs * 1_000_000L;
        while (started && written < index + count) {
            long left = (until - System.nanoTime()) / 1_000_000L;
            if (left <= 0) break;
            try { wait(left); } catch (InterruptedException e) { Thread.currentThread().interrupt(); break; }
        }
        if (!started || index < 0 || index < written - KEEP || index + count > written) {
            java.util.Arrays.fill(out, 0, count, (short) 0);
            return false;
        }
        for (int i = 0; i < count; i++) out[i] = ring[(int) ((index + i) % KEEP)];
        return true;
    }

    /**
     * How long after the reference its echo reaches the microphone, up to two seconds. Both are
     * halved to 8 kHz; the last two seconds of microphone are matched against the last four of
     * the reference. A delay counts once two measurements in a row agree.
     */
    static final class Delay {
        private static final int N = 32_768, HALF = N / 2;
        private final float[] mic = new float[HALF], ref = new float[N];
        private int filled, since, last = -1;
        private final double[] sum = new double[HALF];
        private final double[] ar = new double[N], ai = new double[N], br = new double[N], bi = new double[N];

        /** 10 ms at 16 kHz of each, side by side with no delay applied. The delay in samples at 16 kHz, or -1. */
        int feed(short[] m, int mAt, short[] r) {
            final int n = RATE / 200;
            System.arraycopy(mic, n, mic, 0, HALF - n);
            System.arraycopy(ref, n, ref, 0, N - n);
            for (int i = 0; i < n; i++) {
                mic[HALF - n + i] = (m[mAt + 2 * i] + m[mAt + 2 * i + 1]) / 65536f;
                ref[N - n + i] = (r[2 * i] + r[2 * i + 1]) / 65536f;
            }
            filled = Math.min(N, filled + n);
            since += n;
            if (filled < HALF || since < 8000) return -1;
            since = 0;
            return measure();
        }

        private int measure() {
            double me = 0, re = 0;
            for (float v : mic) me += v * v;
            for (float v : ref) re += v * v;
            if (Math.sqrt(re / N) < 0.001 || Math.sqrt(me / HALF) < 0.0003) return -1;
            java.util.Arrays.fill(ai, 0);
            java.util.Arrays.fill(bi, 0);
            for (int i = 0; i < N; i++) {
                ar[i] = i < HALF ? 0 : mic[i - HALF];
                br[i] = ref[i];
            }
            fft(ar, ai, false);
            fft(br, bi, false);
            for (int k = 0; k < N; k++) {
                double hz = Math.min(k, N - k) * 8000.0 / N;
                double x = ar[k] * br[k] + ai[k] * bi[k], y = ai[k] * br[k] - ar[k] * bi[k];
                double size = Math.hypot(x, y);
                // Only where a small speaker and a phone microphone both really work.
                if (hz < 200 || hz > 3600 || size < 1e-12) { ar[k] = 0; ai[k] = 0; }
                else { ar[k] = x / size; ai[k] = y / size; }
            }
            fft(ar, ai, true);
            int at = 0;
            double best = 0, energy = 0;
            for (int i = 0; i < HALF; i++) {
                sum[i] = sum[i] * 0.6 + ar[i];
                energy += sum[i] * sum[i];
                if (Math.abs(sum[i]) > best) { best = Math.abs(sum[i]); at = i; }
            }
            if (best < 9 * Math.sqrt(energy / HALF)) { last = -1; return -1; }
            boolean agreed = last >= 0 && Math.abs(last - at) <= 80;
            last = at;
            return agreed ? at * 2 : -1;
        }

        private static void fft(double[] re, double[] im, boolean back) {
            int n = re.length;
            for (int i = 1, j = 0; i < n; i++) {
                int bit = n >> 1;
                for (; (j & bit) != 0; bit >>= 1) j ^= bit;
                j ^= bit;
                if (i < j) {
                    double t = re[i]; re[i] = re[j]; re[j] = t;
                    t = im[i]; im[i] = im[j]; im[j] = t;
                }
            }
            for (int len = 2; len <= n; len <<= 1) {
                double ang = (back ? 2 : -2) * Math.PI / len, wr = Math.cos(ang), wi = Math.sin(ang);
                for (int i = 0; i < n; i += len) {
                    double cr = 1, ci = 0;
                    for (int k = 0; k < len / 2; k++) {
                        int u = i + k, v = u + len / 2;
                        double x = re[v] * cr - im[v] * ci, y = re[v] * ci + im[v] * cr;
                        re[v] = re[u] - x; im[v] = im[u] - y;
                        re[u] += x; im[u] += y;
                        double t = cr * wr - ci * wi;
                        ci = cr * wi + ci * wr;
                        cr = t;
                    }
                }
            }
        }
    }

    /**
     * The reference lined up with one microphone, 10 ms at a time. [LEAD]: the two recorders'
     * clocks are only known to a few tens of milliseconds, so the search starts a little ahead of
     * the microphone's own time.
     */
    static final class Aligned {
        static final int FRAME = RATE / 100;
        private static final int LEAD = RATE * 6 / 100, AHEAD = RATE * 4 / 100, REACH = RATE / 4;
        private final HaleyEchoReference source;
        private final Delay delay = new Delay();
        private final short[] plain = new short[FRAME];
        private long fed, baseNs, plainAt = Long.MIN_VALUE;
        private boolean based;
        private int shift;

        Aligned(HaleyEchoReference source, int shift) { this.source = source; this.shift = shift; }

        /** Samples the reference is held back (measured so far). */
        int shift() { return shift; }

        /** The next microphone samples were heard from [ns] on; [waiting] earlier ones are still to be framed. */
        void clock(long ns, int waiting) {
            long base = ns - (fed + waiting) * NS;
            if (!based || Math.abs(base - baseNs) > 25_000_000L) { baseNs = base; based = true; }
        }

        /** Fills [out] with the reference for the microphone frame [mic] at [at]. True when the delay changed. */
        boolean next(short[] mic, int at, short[] out) {
            long want = source.indexAt(baseNs + fed * NS) + LEAD;
            // Kept running sample by sample; only a real jump (over 25 ms) moves it.
            if (plainAt == Long.MIN_VALUE || Math.abs(want - plainAt) > RATE / 40) plainAt = want;
            source.read(plainAt, plain, FRAME, 120);
            int measured = delay.feed(mic, at, plain);
            boolean moved = false;
            if (measured >= 0) {
                int rest = measured - shift;
                // The canceller finds the last part itself; only a delay out of its easy reach,
                // or an echo before its sound, which it could never follow, moves the reference.
                if ((rest < RATE / 200 && shift > 0) || rest > REACH) {
                    shift = Math.max(0, measured - AHEAD);
                    moved = true;
                }
            }
            source.read(plainAt - shift, out, FRAME, 0);
            plainAt += FRAME;
            fed += FRAME;
            return moved;
        }
    }
}
