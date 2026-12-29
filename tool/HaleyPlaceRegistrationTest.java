package com.local.haley.agent;

import java.util.Set;

public final class HaleyPlaceRegistrationTest {
    static void check(boolean valid, String what) {
        if (!valid) throw new AssertionError(what);
    }

    public static void main(String[] args) {
        check(HaleyContextWatch.activePlace("current", Set.of("Home"), "current", "Home"), "registered place");
        check(!HaleyContextWatch.activePlace("current", Set.of("Home"), "old", "Home"), "old callback for same name");
        check(!HaleyContextWatch.activePlace("current", Set.of("Home"), "current", "Work"), "wrong place");
        check(!HaleyContextWatch.activePlace(null, Set.of("Home"), "old", "Home"), "disabled place watch");
        long nowNs = 100_000_000_000L;
        check(Boolean.TRUE.equals(HaleyContextWatch.placeBaseline(90f, 20f, nowNs - 10, nowNs)), "confidently inside");
        check(Boolean.FALSE.equals(HaleyContextWatch.placeBaseline(195f, 20f, nowNs - 10, nowNs)), "confidently outside");
        check(HaleyContextWatch.placeBaseline(145f, 20f, nowNs - 10, nowNs) == null, "accuracy spans boundary");
        check(HaleyContextWatch.placeBaseline(70f, 10f, nowNs - 70_000_000_000L, nowNs) == null, "stale fix");
        check(HaleyContextWatch.placeBaseline(70f, 10f, nowNs + 10, nowNs) == null, "future fix");
        check(HaleyContextWatch.placeBaseline(70f, Float.NaN, nowNs - 10, nowNs) == null, "unknown accuracy");
        System.out.println("Place registration and baseline checks passed");
    }
}
