package com.local.haley.agent;

/** Host check of the quiet microphone's gain (plain javac). The levels are the owner's phone's, Dec 13. */
public final class HaleyMicGainTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }
    static float after(HaleyMicGain g, float peak) { float[] f = {peak, -peak / 2, 0f}; g.raise(f); return f[0]; }

    public static void main(String[] args) {
        HaleyMicGain g = new HaleyMicGain();
        g.settle(0.0011);
        check(Math.abs(after(g, 0.011f) - 0.06f) < 0.002f, "faint speech in a quiet room is turned up");
        g.settle(0.006);
        check(after(g, 0.157f) == 0.157f, "a loud enough microphone is left alone");
        g.settle(0.0005);
        check(g.now() == HaleyMicGain.MOST, "never more than the most");
        check(after(g, 0.4f) <= 0.7001f, "close speech does not clip");
        check(after(g, 0.1f) < 0.2f, "and it stays down for that utterance");
        check(after(g, 1f) == 1f, "full scale is untouched");
        g.settle(0.0015);
        float[] wake = {0f, 0f, 0.01f};
        double raw = g.prepareWake(wake, 2);
        check(Math.abs(raw - 0.01) < 1e-6, "partial frame logged before boost");
        check(Math.abs(wake[2] - 0.04) < 1e-6, "wake and live use the same gain");
        check(g.prepareWake(new float[0], 512) == 0, "empty handoff");
        float[] close = {-0.9f, 0.1f};
        g.prepareWake(close, 512);
        check(close[0] == -0.9f && g.now() == 1f, "wake peak protects the following live audio");
        System.out.println(fails == 0 ? "PASS" : fails + " failed");
        if (fails > 0) System.exit(1);
    }
}
