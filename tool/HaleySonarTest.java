package com.local.haley.agent;

import java.util.Random;

/** Host check of distance by echo, on a made-up room (javac with android.jar; no device). */
public final class HaleySonarTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }

    /** Chirps heard directly, ringing in the case, and coming back from [metres]{distance, strength}. */
    static short[] room(double noise, double direct, double driftPpm, double[]... metres) {
        double[] c = HaleySonar.chirp(false);
        Random r = new Random(7);
        double[] out = new double[HaleySonar.GAP * HaleySonar.TIMES + 12_000];
        for (int n = 0; n < HaleySonar.TIMES; n++) {
            double start = (3_000 + n * HaleySonar.GAP) * (1 + driftPpm / 1e6);
            add(out, c, start, direct);
            for (int k = 1; k < 8; k++) add(out, c, start + k * 9, direct * Math.pow(0.5, k)); // the case ringing
            for (double[] m : metres) add(out, c, start + (2 * m[0] - 0.1) / 343 * HaleySonar.RATE, m[1]);
        }
        short[] s = new short[out.length];
        for (int i = 0; i < s.length; i++) s[i] = (short) Math.max(-32768, Math.min(32767, out[i] + r.nextGaussian() * noise));
        return s;
    }
    static void add(double[] out, double[] c, double at, double size) {
        int i0 = (int) Math.floor(at);
        double f = at - i0;
        for (int i = 0; i < c.length; i++) {
            if (i0 + i + 1 >= out.length) return;
            out[i0 + i] += size * c[i] * (1 - f);
            out[i0 + i + 1] += size * c[i] * f;
        }
    }
    static void near(double want, short[] heard, String what) {
        HaleySonar.Echo e = HaleySonar.measure(heard, 343);
        check(Math.abs(e.metres() - want) < 0.05, what + ": got " + e);
    }

    public static void main(String[] a) {
        for (double d : new double[] {0.5, 1.0, 1.83, 3.2, 4.6}) {
            near(d, room(60, 6000, 0, new double[] {d, 900 / d}), "wall at " + d);
        }
        near(2.4, room(60, 6000, 80, new double[] {2.4, 350}), "clocks that drift");
        near(2.5, room(150, 6000, 0, new double[] {0.8, 200}, new double[] {2.5, 400}), "a wall behind a small thing");
        check("NONE".equals(HaleySonar.measure(room(60, 6000, 0), 343).why()), "open air gives no distance");
        check("FAINT".equals(HaleySonar.measure(room(400, 2, 0), 343).why()), "volume off");
        check("SHORT".equals(HaleySonar.measure(new short[5000], 343).why()), "cut short");
        check(HaleySonar.measure(new short[HaleySonar.GAP * 30], 343).why() != null, "silence gives no distance");
        check(HaleySonar.words(new HaleySonar.Echo(1.83, null)).contains("6 feet away, or 1.8 meters"), HaleySonar.words(new HaleySonar.Echo(1.83, null)));
        for (String s : new String[] {"how far away is the wall", "how far is the wall?", "measure the distance to the wall", "Haley, use your sonar".replace(",", ""), "how far am i from the wall", "how far is the ceiling", "measure the distance"}) {
            check(HaleySonar.ASK.matcher(s).matches(), s);
        }
        for (String s : new String[] {"how far is walmart", "how far away is the moon", "how far is the nearest gas station", "what is sonar", "measure the distance to chicago"}) {
            check(!HaleySonar.ASK.matcher(s).matches(), s);
        }
        System.out.println(fails == 0 ? "PASS" : fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
