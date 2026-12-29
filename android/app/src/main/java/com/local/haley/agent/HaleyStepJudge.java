package com.local.haley.agent;

import java.util.Arrays;
import java.util.List;

/**
 * Which of the phone's steps were walked. The step sensor only feels shaking, and a car, a bus or a
 * mower shakes too (owner, Dec 14). Walking has a rhythm, and nobody walks at driving speed. Plain
 * numbers in and out, so it runs on a computer as well.
 */
final class HaleyStepJudge {
    private HaleyStepJudge() {}

    /** A pause longer than this starts a new stretch. */
    static final long PAUSE = 2_500;
    /** Fewer steps in a row than this are a bump, not a walk. */
    static final int FEWEST = 5;
    /** A sprinter's speed in metres a second: faster is a ride. */
    static final double RIDE = 7.0;
    /** How far in time a fix at driving speed speaks for the steps around it. */
    static final long AROUND = 150_000;

    /**
     * Walked steps among [at] (milliseconds, rising). [rides] are the times of fixes at driving
     * speed, [walks] those at walking speed: the nearer one decides.
     */
    static int walked(long[] at, long[] rides, long[] walks) {
        int good = 0, from = 0;
        for (int i = 1; i <= at.length; i++) {
            if (i < at.length && at[i] - at[i - 1] <= PAUSE) continue;
            if (i - from >= FEWEST && rhythm(at, from, i)) {
                for (int k = from; k < i; k++) if (!riding(at[k], rides, walks)) good++;
            }
            from = i;
        }
        return good;
    }

    record Batch(int seen, int walked, double kept) {}

    /** A detector flush can include events later than this raw counter snapshot. */
    static Batch settle(List<Long> pendingNanos, long previousNanos, long capturedNanos,
                        double delta, long[] rides, long[] walks) {
        if (capturedNanos < previousNanos) return new Batch(0, 0, 0);
        long[] due = pendingNanos.stream()
                .filter(t -> t > previousNanos && t <= capturedNanos)
                .mapToLong(t -> t / 1_000_000L)
                .sorted().toArray();
        pendingNanos.removeIf(t -> t <= capturedNanos);
        int good = walked(due, rides, walks);
        double unseen = Math.max(0, delta - due.length);
        return new Batch(due.length, good, Math.min(delta, good + unseen));
    }

    /** Half or more of the gaps are close to the usual one, and that one is a walker's or a runner's. */
    static boolean rhythm(long[] at, int from, int to) {
        long[] gaps = new long[to - from - 1];
        for (int i = 0; i < gaps.length; i++) gaps[i] = at[from + i + 1] - at[from + i];
        long[] sorted = gaps.clone();
        Arrays.sort(sorted);
        long usual = sorted[sorted.length / 2];
        if (usual < 220 || usual > 1_400) return false;
        int close = 0;
        for (long g : gaps) if (Math.abs(g - usual) * 10 <= usual * 3) close++;
        return close * 2 >= gaps.length;
    }

    static boolean riding(long t, long[] rides, long[] walks) {
        long ride = nearest(t, rides);
        return ride <= AROUND && ride <= nearest(t, walks);
    }

    private static long nearest(long t, long[] all) {
        long best = Long.MAX_VALUE;
        for (long a : all) best = Math.min(best, Math.abs(a - t));
        return best;
    }
}
