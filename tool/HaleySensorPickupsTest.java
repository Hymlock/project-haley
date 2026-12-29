package com.local.haley.agent;

/** Host check of pickup counting: still-then-lift counts once; the rest never. */
public final class HaleySensorPickupsTest {
    static int fails = 0, checks = 0;

    static void check(boolean ok, String what) {
        checks++;
        if (!ok) {
            fails++;
            System.out.println("FAIL " + what);
        }
    }

    public static void main(String[] args) {
        double[] still = {9.8, 9.9, 9.7, 9.8, 9.9, 9.8, 9.7, 9.9};
        check(HaleySensorPickups.count(still) == 0, "lying still is not a pickup");
        double[] lift = {9.8, 9.9, 9.7, 9.8, 14.0, 16.5, 12.0, 10.5};
        check(HaleySensorPickups.count(lift) == 1, "still then lifted counts once");
        double[] walking = {14.0, 16.0, 12.0, 15.0, 14.0, 16.5, 12.0, 10.5};
        check(HaleySensorPickups.count(walking) == 0, "already moving is not a pickup");
        double[] tremor = {9.8, 10.4, 9.7, 9.8, 10.2, 9.9, 9.7, 9.8};
        check(HaleySensorPickups.count(tremor) == 0, "a tremor is not a pickup");
        check(HaleySensorPickups.count(new double[]{9.8, 20.0}) == 0, "too short a window counts nothing");
        check(HaleySensorPickups.count(null) == 0, "no window counts nothing");
        System.out.println(fails == 0 ? "PASS " + checks + " checks" : "FAILED " + fails + "/" + checks);
        if (fails > 0) System.exit(1);
    }
}
