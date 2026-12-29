package com.local.haley.agent;

public final class HaleyDigestOrderTest {
    private static final long CUTOFF = 10, SINCE = 50, UNTIL = 80;
    private static int checked;

    private static void check(boolean condition) {
        checked++;
        if (!condition) throw new AssertionError("Digest order assertion " + checked);
    }

    public static void main(String[] args) {
        check(!HaleyDigestOrder.includes(49, 8, CUTOFF, SINCE, UNTIL, false, true, null));
        check(HaleyDigestOrder.includes(49, 8, CUTOFF, SINCE, UNTIL, false, true, 7L));
        check(!HaleyDigestOrder.includes(72, 7, CUTOFF, SINCE, UNTIL, false, true, 7L));
        check(!HaleyDigestOrder.includes(8, 9, CUTOFF, SINCE, UNTIL, false, true, 7L));
        check(HaleyDigestOrder.includes(50, 0, CUTOFF, SINCE, UNTIL, true, false, null));
        check(!HaleyDigestOrder.includes(50, 0, CUTOFF, SINCE, UNTIL, false, true, null));
        check(!HaleyDigestOrder.includes(81, 9, CUTOFF, SINCE, UNTIL, true, false, null));
        check(HaleyDigestOrder.includes(81, 9, CUTOFF, SINCE, UNTIL, false, true, null));
        check(!HaleyDigestOrder.includes(81, 0, CUTOFF, SINCE, UNTIL, false, true, null));
        check(HaleyDigestOrder.next(7, 3) == 8);
        check(HaleyDigestOrder.next(7, 10) == 11);
        check(HaleyDigestOrder.next(0, 0) == 1);
        check(HaleyDigestOrder.mayConsume(null, null, 7, 8));
        check(HaleyDigestOrder.mayConsume(7L, 7L, 8, 9));
        check(!HaleyDigestOrder.mayConsume(7L, 8L, 9, 9));
        check(!HaleyDigestOrder.mayConsume(7L, 7L, 6, 9));
        check(!HaleyDigestOrder.mayConsume(7L, 7L, 10, 9));
        check(HaleyDigestOrder.mayConsume(8L, 8L, 8, 8));
        System.out.println(checked + " durable notification order assertions passed.");
    }
}
