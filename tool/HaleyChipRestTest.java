package com.local.haley.agent;

public final class HaleyChipRestTest {
    public static void main(String[] a) {
        long t = 1_797_000_000_000L, hour = 3_600_000L;
        assert !HaleyChipRest.resting(false, 0, 0, t);
        assert !HaleyChipRest.resting(false, 1, t, t + 1) : "one crash is tried again";
        assert HaleyChipRest.resting(false, 2, t, t + hour);
        assert HaleyChipRest.resting(true, 0, t, t + hour);
        assert !HaleyChipRest.resting(true, 0, t, t + 24 * hour) : "a day later the chip is tried again";
        assert !HaleyChipRest.resting(true, 5, 0, t) : "a mark without a time is from an older Haley";
        assert !HaleyChipRest.resting(true, 0, t, t - hour) : "a clock set back never rests it longer";
        assert HaleyChipRest.engineCrash(5, 0) && HaleyChipRest.engineCrash(2, 11) && HaleyChipRest.engineCrash(2, 6);
        // Ended by the phone (signal 9), low memory, frozen screen, stopped by the owner, updated.
        assert !HaleyChipRest.engineCrash(2, 9);
        for (int r : new int[]{0, 1, 3, 4, 6, 10, 11, 13, 16}) assert !HaleyChipRest.engineCrash(r, 0);
    }
}
