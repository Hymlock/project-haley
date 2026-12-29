package com.local.haley.agent;

/**
 * What Android's next alarm proves about one alarm in the Clock's list whose switch was pressed.
 * Android names only the very next alarm of the whole phone, so an earlier one, of any app, hides
 * the rest: that is neither a yes nor a no.
 */
public final class HaleyAlarmProof {
    private HaleyAlarmProof() { }

    public static final int NO = -1, UNKNOWN = 0, YES = 1;

    /**
     * @param on     what the switch was pressed to
     * @param soon   the row rings the next time the clock shows its time, at [due]
     * @param nextAt when Android's next alarm rings, 0 when there is none
     * @param same   that is the row's hour and minute
     * @param ours   the Clock app set it, and no other alarm of that time seen there is on
     * @param was    before the press, the next alarm was this row's
     */
    public static int of(boolean on, boolean soon, long due, long nextAt, boolean same, boolean ours, boolean was) {
        if (nextAt == 0) return on ? NO : YES;
        // The first alarm of all comes later than this one would: this one is not set.
        if (soon && nextAt > due + 60_000) return on ? NO : YES;
        if (same) return !ours ? UNKNOWN : on ? YES : NO;
        return !on && was ? YES : UNKNOWN;
    }
}
