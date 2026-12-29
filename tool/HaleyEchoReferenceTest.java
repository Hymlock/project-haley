// Host check of HaleyEchoReference: the delay of whatever the phone plays is found from the sound
// itself (phone speaker, headset, car radio: anything up to two seconds), with the owner talking
// and noise in the room, and the reference then arrives just before its echo.
// javac -d %TEMP%/echot HaleyEchoReference.java tool/HaleyEchoReferenceTest.java
package com.local.haley.agent;

import java.util.Random;

public final class HaleyEchoReferenceTest {
    static int fails = 0;
    static void check(boolean ok, String what) { System.out.println((ok ? "ok   " : "FAIL ") + what); if (!ok) fails++; }

    static double lp;
    /** Music-like: coloured noise with beats. */
    static double[] music(int n, long seed) {
        Random r = new Random(seed);
        double[] out = new double[n];
        double a = 0, b = 0;
        for (int i = 0; i < n; i++) {
            a = 0.85 * a + 0.15 * r.nextGaussian();
            b = 0.2 * b + 0.8 * r.nextGaussian();
            double beat = 0.3 + 0.7 * Math.exp(-((i % 8000) / 2500.0));
            out[i] = (a * 0.35 + b * 0.05 + 0.08 * Math.sin(i * 2 * Math.PI * 440 / 16000)) * beat;
        }
        return out;
    }

    static double[] owner(int n) {
        double[] out = new double[n];
        for (int i = 0; i < n; i++) {
            double t = i / 16000.0, env = Math.max(0, Math.sin(2 * Math.PI * 2.3 * t));
            for (int h = 1; h < 14; h++) out[i] += 0.05 * env * Math.sin(2 * Math.PI * 130 * h * t * (1 + 0.02 * Math.sin(5 * t))) / h;
        }
        return out;
    }

    /** Plays both streams through on one clock; returns the final distance (ms) between reference and echo, or NaN. */
    static double run(int delayMs, double gain, boolean talk, double noise, int seconds, int firstShift) {
        final int rate = 16000, n = rate * seconds, d = delayMs * 16;
        double[] far = music(n, 5), me = owner(n);
        short[] f = new short[n], m = new short[n];
        Random r = new Random(9);
        lp = 0;
        for (int i = 0; i < n; i++) {
            f[i] = (short) (far[i] * 20000);
            double e = i >= d ? far[i - d] * gain : 0;
            lp = 0.6 * lp + 0.4 * e;
            double x = lp + (talk ? me[i] * 0.4 : 0) + noise * r.nextGaussian();
            m[i] = (short) Math.max(-32768, Math.min(32767, x * 20000));
        }
        HaleyEchoReference ref = new HaleyEchoReference();
        HaleyEchoReference.Aligned line = new HaleyEchoReference.Aligned(ref, firstShift);
        long t0 = 50_000_000_000L;
        short[] chunk = new short[320], out = new short[160];
        int wrote = 0, changes = 0;
        final int stop = n - 4000;
        for (int at = 0; at + 160 <= stop; at += 160) {
            // The reference arrives in 20 ms pieces, up to 15 ms late, ahead of the microphone's reading.
            while (wrote + 320 <= n && wrote < at + 160 + 2000) {
                System.arraycopy(f, wrote, chunk, 0, 320);
                wrote += 320;
                ref.write(chunk, 320, t0 + wrote * 62_500L + r.nextInt(15_000_000));
            }
            line.clock(t0 + at * 62_500L, 0);
            if (line.next(m, at, out)) changes++;
        }
        // Where is the last reference frame in what was played?
        int end = stop / 160 * 160 - 160, found = -1;
        for (int s = Math.max(0, end - 40000); s + 160 <= n && found < 0; s++) {
            int k = 0;
            while (k < 160 && f[s + k] == out[k]) k++;
            if (k == 160) found = s;
        }
        if (found < 0) return Double.NaN;
        double ahead = (found - (end - d)) / 16.0; // how far before its echo the reference arrives
        System.out.printf("     delay %d ms talk=%s noise=%.3f: reference %.0f ms before its echo, %d change(s)%n", delayMs, talk, noise, ahead, changes);
        return ahead;
    }

    public static void main(String[] a) {
        double[][] cases = {{20, 0.5, 0, 0}, {60, 0.3, 1, 0.005}, {180, 0.4, 0, 0.01}, {320, 0.25, 1, 0.005},
                {600, 0.5, 0, 0.005}, {950, 0.2, 1, 0.01}, {1700, 0.4, 1, 0.005}};
        for (double[] c : cases) {
            double ahead = run((int) c[0], c[1], c[2] > 0, c[3], 14, 0);
            check(ahead >= 0 && ahead <= 330, "delay " + (int) c[0] + " ms is inside the canceller's reach");
        }
        // Back from the car to the phone's own speaker: a remembered long delay is given up.
        double back = run(40, 0.5, false, 0.005, 14, 900 * 16);
        check(back >= 0 && back <= 330, "a remembered delay that is now too long is corrected");
        // Nothing of it in the microphone (headphones): no delay is made up.
        HaleyEchoReference.Delay none = new HaleyEchoReference.Delay();
        double[] far = music(16000 * 20, 3), other = music(16000 * 20, 77), me = owner(16000 * 20);
        short[] f = new short[160], m = new short[160];
        int made = 0;
        for (int at = 0; at + 160 <= far.length; at += 160) {
            for (int i = 0; i < 160; i++) { f[i] = (short) (far[at + i] * 20000); m[i] = (short) (other[at + i] * 6000 + me[at + i] * 9000); }
            if (none.feed(m, 0, f) >= 0) made++;
        }
        check(made == 0, "headphones: no delay made up (" + made + ")");
        HaleyEchoReference quiet = new HaleyEchoReference();
        quiet.write(new short[320], 320, 1_000_000_000L);
        check(!quiet.audible(4000), "silence is not something playing");
        System.out.println(fails == 0 ? "PASS" : fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
