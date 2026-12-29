package com.local.haley.agent;

/** Host check for HaleyLoadRetry (production class). */
public final class HaleyLoadRetryTest {
    private static void require(boolean ok, String what) { if (!ok) throw new AssertionError(what); }
    public static void main(String[] a) {
        long st = 111, h = HaleyLoadRetry.FIRST_REST_MS, t = 1_000_000_000L;
        require(HaleyLoadRetry.waitMs(null, st, t) == 0, "no mark: try");
        require(HaleyLoadRetry.cutShort("", st) == 1 && HaleyLoadRetry.waitMs("", st, t) == 0, "Dec 19 empty mark: one, try again");
        require(HaleyLoadRetry.cutShort("99 5 " + t, st) == 0, "older install: fresh");
        require(HaleyLoadRetry.waitMs(HaleyLoadRetry.mark(st, 1, t), st, t + 1) == 0, "one cut short: retry at once");
        require(HaleyLoadRetry.waitMs(HaleyLoadRetry.mark(st, 2, t), st, t + 1) == h - 1, "two: rest an hour");
        require(HaleyLoadRetry.waitMs(HaleyLoadRetry.mark(st, 2, t), st, t + h) == 0, "after the hour: try");
        require(HaleyLoadRetry.rest(3) == 2 * h && HaleyLoadRetry.rest(4) == 4 * h, "doubles");
        require(HaleyLoadRetry.rest(50) == HaleyLoadRetry.LONGEST_REST_MS, "never more than a day");
        require(HaleyLoadRetry.waitMs(HaleyLoadRetry.mark(st, 50, t), st, t + HaleyLoadRetry.LONGEST_REST_MS) == 0, "tried again after a day");
        require(HaleyLoadRetry.waitMs(HaleyLoadRetry.mark(st, 9, t), st, t - 5) == 0, "clock set back: try");
        require(HaleyLoadRetry.cutShort("x y", st) == 1, "unreadable: counts once");
        System.out.println("PASS HaleyLoadRetry: 11 checks");
    }
}
