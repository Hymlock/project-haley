package com.local.haley.agent;

import java.util.Random;

/** javac with HaleyMicCheck.java, then run. */
public final class HaleyMicCheckTest {
    static short[] noise(int ms, double rms, long seed) {
        Random r = new Random(seed);
        short[] out = new short[16 * ms];
        for (int i = 0; i < out.length; i++) out[i] = (short) Math.round(r.nextGaussian() * rms);
        return out;
    }
    static HaleyMicCheck.State feed(HaleyMicCheck c, short[] pcm) {
        HaleyMicCheck.State s = HaleyMicCheck.State.LISTENING;
        for (int at = 0; at < pcm.length; at += 512) {
            short[] f = java.util.Arrays.copyOfRange(pcm, at, Math.min(at + 512, pcm.length));
            s = c.add(f, f.length);
        }
        return s;
    }
    static void is(Object want, Object got) { if (want != got) throw new AssertionError(want + " but " + got); }
    public static void main(String[] a) {
        HaleyMicCheck hiss = new HaleyMicCheck(1500);
        is(HaleyMicCheck.State.LISTENING, feed(hiss, noise(1400, 20, 1)));
        is(HaleyMicCheck.State.FLAT, feed(hiss, noise(300, 20, 2)));
        HaleyMicCheck voice = new HaleyMicCheck(1500);
        feed(voice, noise(500, 20, 3));
        is(HaleyMicCheck.State.HEARD, feed(voice, noise(300, 900, 4)));
        is(HaleyMicCheck.State.HEARD, feed(voice, noise(3000, 20, 5)));
        System.out.println("HaleyMicCheckTest passed");
    }
}
