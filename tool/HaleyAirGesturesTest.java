package com.local.haley.agent;

/** Host check of which hand movement is which gesture (javac with android.jar, the Flutter jar and stubs). */
public final class HaleyAirGesturesTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }
    static String pass(HaleyAirGestures.Hand h, long from, long to) { h.feed(true, from); h.feed(true, from + 5); return h.feed(false, to); }

    public static void main(String[] a) {
        HaleyAirGestures.Hand h = new HaleyAirGestures.Hand();
        check("maybe_wave".equals(pass(h, 1000, 1200)) && h.alone(1200), "one wave");
        check(!h.alone(1200), "counted once");
        check("maybe_wave".equals(pass(h, 5000, 5100)) && "double_wave".equals(pass(h, 5300, 5500)), "two waves are a double");
        check(!h.alone(5100), "a double is not also a wave");
        check("palm_hover".equals(pass(h, 9000, 10500)), "a held palm");
        check(pass(h, 20000, 30000) == null && pass(h, 40000, 40010) == null, "a pocket and a flicker are nothing");
        check(h.feed(false, 50000) == null, "far with nothing before it");
        System.out.println(fails == 0 ? "PASS" : "FAILED");
        if (fails > 0) System.exit(1);
    }
}
