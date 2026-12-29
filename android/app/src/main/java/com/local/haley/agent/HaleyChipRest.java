package com.local.haley.agent;

/** When an engine is kept off the graphics chip, and for how long. Plain Java, checked on the PC. */
final class HaleyChipRest {
    private HaleyChipRest() {}

    static final long REST_MS = 24L * 60 * 60 * 1000;

    /** One failure the engine reported, or two crashes, rest the chip for a day; then it is tried again. */
    static boolean resting(boolean failed, int crashes, long lastAt, long now) {
        return (failed || crashes >= 2) && lastAt > 0 && now >= lastAt && now - lastAt < REST_MS;
    }

    /**
     * Whether Android's record of an ended process shows the engine itself going wrong. The phone ending
     * Haley to save memory or battery, an update, the owner stopping her and a frozen screen do not.
     * Numbers are ApplicationExitInfo's: 5 native crash, 2 ended by a signal (status is the signal).
     */
    static boolean engineCrash(int reason, int status) {
        return reason == 5 || reason == 2 && (status == 4 || status == 6 || status == 7 || status == 8 || status == 11);
    }
}
