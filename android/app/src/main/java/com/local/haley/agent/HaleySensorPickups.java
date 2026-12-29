package com.local.haley.agent;

/**
 * Pickup counting from one motion window (brief step 4): the phone was still,
 * then it was lifted and carried. One count per window at most; a window that
 * starts already moving, or never settles into carrying, counts nothing.
 * Pure arithmetic so the whole rule runs in tool/HaleySensorPickupsTest.java.
 */
final class HaleySensorPickups {
    private HaleySensorPickups() {}

    /** Magnitudes (m/s^2, gravity included) in time order. */
    static int count(double[] mags) {
        if (mags == null || mags.length < 8) return 0;
        int half = mags.length / 2;
        double still = 0, moving = 0;
        for (int i = 0; i < half; i++) still = Math.max(still, Math.abs(mags[i] - 9.80665));
        for (int i = half; i < mags.length; i++) moving = Math.max(moving, Math.abs(mags[i] - 9.80665));
        // Still in hand or on a table first (never more than a tremor), then a
        // real lift: at least 3 m/s^2 away from rest at its strongest.
        return still < 1.0 && moving > 3.0 ? 1 : 0;
    }
}
