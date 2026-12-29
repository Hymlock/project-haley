package com.local.haley.agent;

public final class HaleySpeedSampleTest {
    private static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    public static void main(String[] args) {
        check(HaleySpeedSample.accept(10, 11, 12, true, 10, 0.5) == 10d, "fresh exact speed");
        check(HaleySpeedSample.accept(10, 9, 12, true, 10, 0.5) == null, "previous cached fix");
        check(HaleySpeedSample.accept(10, 13, 12, true, 10, 0.5) == null, "future timestamp");
        check(HaleySpeedSample.accept(10, 11, 5_000_000_012L, true, 10, 0.5) == null, "stale delivery");
        check(HaleySpeedSample.accept(10, 11, 12, false, 0, 0.5) == null, "not a measured zero");
        check(HaleySpeedSample.accept(10, 11, 12, true, 0, 0.5) == 0d, "measured stationary speed");
        check(HaleySpeedSample.accept(10, 11, 12, true, 10, 3) == null, "uncertain speed");
        check(HaleySpeedSample.accept(10, 11, 12, true, 10, -1) == 10d, "older API omits speed accuracy");
        check(HaleySpeedSample.accept(10, 11, 12, true, Double.NaN, 0) == null, "bad sensor value");
        check(HaleySpeedSample.accept(10, 11, 12, true, -0.1, 0) == null, "negative sentinel");
        System.out.println("10 synthetic GPS speed freshness and accuracy checks passed");
    }
}
