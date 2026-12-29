package com.local.haley.agent;

import java.io.File;

/**
 * Storage budget for the wake self-training loop (owner, Dec 7: 300 to 500 MB, 1 GB at most).
 * Everything the loop keeps lives in one private folder; this class measures it and says what
 * may still be written. Plain Java, so it is tested on the PC.
 */
final class HaleyWakeBudget {
    static final long MB = 1024L * 1024L;
    /** Where the loop trims itself back to: inside the owner's 300 to 500 MB range. */
    static final long TARGET_BYTES = 400 * MB;
    /** Never more than this, whatever happens: a write that would pass it is refused. */
    static final long MAX_BYTES = 1024 * MB;

    final long target, max;

    HaleyWakeBudget() { this(TARGET_BYTES, MAX_BYTES); }

    /** Smaller limits for tests; the phone always uses the owner's numbers. */
    HaleyWakeBudget(long target, long max) {
        if (target <= 0 || max < target || max > MAX_BYTES) throw new IllegalArgumentException("bad wake budget");
        this.target = target;
        this.max = max;
    }

    /** Bytes the folder uses now (files under it, any depth). 0 when it does not exist. */
    static long used(File dir) {
        if (dir == null || !dir.exists()) return 0;
        if (dir.isFile()) return dir.length();
        long sum = 0;
        File[] files = dir.listFiles();
        if (files != null) for (File f : files) sum += used(f);
        return sum;
    }

    /** True when writing [adding] more bytes keeps the folder at or under the hard maximum. */
    boolean fits(long used, long adding) { return adding >= 0 && used + adding <= max; }

    /** True when the folder should be trimmed back (oldest first) to the target. */
    boolean overTarget(long used) { return used > target; }

    /** How many fixed-size records of [recordBytes] fit in the target, capped at [countCap]. */
    int records(int recordBytes, int countCap) {
        long n = target / Math.max(1, recordBytes);
        return (int) Math.max(1, Math.min(countCap, n));
    }
}