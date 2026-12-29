package com.local.haley.agent;

/** Host check of when movement is an alarm (javac with android.jar, the Flutter jar and an R stub). */
public final class HaleySentryTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }

    public static void main(String[] a) {
        HaleySentry.Motion m = new HaleySentry.Motion(0);
        check(!m.feed(0, 0, 9.8f, 100) && !m.feed(9, 9, 9, 5_000), "putting it down after arming is not an alarm");
        m.feed(0, 0, 9.8f, 9_800);
        for (long t = 10_200; t < 60_000; t += 200) check(!m.feed(0, 0.1f, 9.8f, t), "lying still, at " + t);
        check(m.feed(4, 4, 14, 60_200), "picked up");
        check(!m.feed(0, 0, 9.8f, 60_400) && !m.feed(4, 4, 14, 66_000), "one alarm in six seconds");
        check(m.feed(0, 0, 9.8f, 66_400), "still being moved");
        System.out.println(fails == 0 ? "PASS" : "FAILED");
        if (fails > 0) System.exit(1);
    }
}
