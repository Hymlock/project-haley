package com.local.haley.agent;

import static com.local.haley.agent.HaleyPlaceReminderProof.Edge.*;

public final class HaleyPlaceReminderProofTest {
    private static void check(Object got, Object want) {
        if (got != want) throw new AssertionError("Expected " + want + "; got " + got);
    }

    public static void main(String[] args) {
        check(HaleyPlaceReminderProof.edge("armed", "new", "old", true, true, true), IGNORE);
        check(HaleyPlaceReminderProof.edge("armed", "new", "new", false, true, true), IGNORE);
        check(HaleyPlaceReminderProof.edge("armed", "new", "new", false, false, true), LEFT);
        check(HaleyPlaceReminderProof.edge("armed", "new", "new", true, false, true), IGNORE);
        check(HaleyPlaceReminderProof.edge("armed", "new", "new", true, true, true), CLAIM);
        check(HaleyPlaceReminderProof.edge("armed", "new", "new", true, true, false), BLOCKED);
        check(HaleyPlaceReminderProof.edge("blocked", "new", "new", true, true, true), IGNORE);
        check(HaleyPlaceReminderProof.edge("posting", "new", "new", true, true, true), IGNORE);
        check(HaleyPlaceReminderProof.edge("canceled", "new", "new", true, true, true), IGNORE);
        check(HaleyPlaceReminderProof.samePlace("Home", 20.0, 30.0, "home", 20.0, 30.0), true);
        check(HaleyPlaceReminderProof.samePlace("Home", 20.0, 30.0, "Home", 20.0, 31.0), false);
        check(HaleyPlaceReminderProof.samePlace("Home", 20.0, 30.0, "Work", 20.0, 30.0), false);
        System.out.println("Place reminder delivery gate checks passed");
    }
}
