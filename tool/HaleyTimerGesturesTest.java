package com.local.haley.agent;

/** Host check of shake and flip detection (javac with android.jar and the Flutter embedding jar). */
public final class HaleyTimerGesturesTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }

    /** Feeds [samples] of {x,y,z} every 20 ms; returns the ms of the first detection, or -1. */
    static long run(float[][] samples) {
        HaleyTimerGestures.Detector d = new HaleyTimerGestures.Detector();
        for (int i = 0; i < samples.length; i++) if (d.feed(samples[i][0], samples[i][1], samples[i][2], i * 20L)) return i * 20L;
        return -1;
    }

    static float[][] repeat(float[] v, int n) { float[][] out = new float[n][]; for (int i = 0; i < n; i++) out[i] = v; return out; }
    static float[][] join(float[][]... parts) {
        int n = 0; for (float[][] p : parts) n += p.length;
        float[][] out = new float[n][]; int k = 0;
        for (float[][] p : parts) for (float[] v : p) out[k++] = v;
        return out;
    }

    public static void main(String[] a) {
        float[] up = {0, 0, 9.8f}, down = {0, 0, -9.8f}, jolt = {20, 5, 20}, hand = {1.5f, 6, 7.5f};
        // Lying face up, then turned face down: detected after half a second down.
        long t = run(join(repeat(up, 50), repeat(down, 40)));
        check(t >= 1500 && t <= 1540, "flip after 500 ms down, got " + t);
        // Two timers: stopping one leaves the other its shake; the last one gone ends the listening.
        HaleyTimerGestures.Ringing two = new HaleyTimerGestures.Ringing();
        two.add(61234); two.add(62234); two.add(-1);
        check(!two.forget(5), "a timer that is not ringing changes nothing");
        check(!two.forget(62234) && two.all().length == 1 && two.all()[0] == 61234, "the other timer still rings");
        check(two.forget(61234) && two.all().length == 0, "the last one ends it");
        // Detection happened, but the owner can revoke the setting before cancellation.
        int[] silenced = {0};
        check(!HaleyTimerGestures.silenceIfEnabled(() -> false, () -> silenced[0]++),
                "revoked gesture does not silence a timer");
        check(silenced[0] == 0, "no cancellation or vibration after revocation");
        check(HaleyTimerGestures.silenceIfEnabled(() -> true, () -> silenced[0]++)
                && silenced[0] == 1, "enabled gesture silences once");
        // Already face down when it rings: not a flip.
        check(run(repeat(down, 100)) == -1, "already face down");
        // Face down for only a moment (put down and picked up): not a flip.
        check(run(join(repeat(up, 20), repeat(down, 10), repeat(up, 50))) == -1, "brief face down");
        // Three hard jolts within a second and a half: a shake.
        float[][] shake = join(repeat(hand, 10), repeat(jolt, 1), repeat(hand, 10), repeat(jolt, 1), repeat(hand, 10), repeat(jolt, 1), repeat(hand, 10));
        check(run(shake) > 0, "shake");
        // Two jolts, or three spread over four seconds (walking, a bump): not a shake.
        check(run(join(repeat(hand, 10), repeat(jolt, 1), repeat(hand, 10), repeat(jolt, 1), repeat(hand, 30))) == -1, "two jolts");
        check(run(join(repeat(jolt, 1), repeat(hand, 100), repeat(jolt, 1), repeat(hand, 100), repeat(jolt, 1))) == -1, "slow jolts");
        // One long hard push counts once, not three times.
        check(run(join(repeat(hand, 5), repeat(jolt, 5), repeat(hand, 20))) == -1, "one long push");
        // Carried in a hand, tilted about: nothing.
        check(run(repeat(hand, 300)) == -1, "held");
        System.out.println(fails == 0 ? "PASS" : fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
