package com.local.haley.agent;

public final class HaleyPanelDisplayPolicyTest {
    public static void main(String[] args) {
        check(0, false, true, true, 90_000, 10_000);
        check(0, false, true, false, 90_000, 10_000);
        check(0, true, false, false, 90_000, 0);
        check(10_000, true, false, false, 90_000, 10_000);
        check(120_000, true, false, true, 90_000, 0);
        check(90_000, true, true, false, 90_000, 10_000);
        check(120_000, true, true, true, 90_000, 10_000);
        check(60_000, true, true, false, 15_000, 10_000);
        check(600_000, true, true, false, 900_000, 10_000);
        System.out.println("9 checks passed");
    }

    private static void check(long expected, boolean visible, boolean card, boolean working,
                              long idle, long followUp) {
        long got = HaleyPanelDisplayPolicy.holdMillis(visible, card, working, idle, followUp);
        if (got != expected) throw new AssertionError("expected " + expected + ", got " + got);
    }
}
