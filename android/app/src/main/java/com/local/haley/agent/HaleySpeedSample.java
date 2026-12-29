package com.local.haley.agent;

/** Pure gate for a fresh speed provided by the GPS, not a distance estimate. */
final class HaleySpeedSample {
    private HaleySpeedSample() { }

    static Double accept(long requested, long observed, long now, boolean hasSpeed, double mps, double accuracy) {
        if (!hasSpeed || observed < requested || observed > now || now - observed > 5_000_000_000L) return null;
        if (!Double.isFinite(mps) || mps < 0 || mps > 400) return null;
        if (accuracy != -1d && (!Double.isFinite(accuracy) || accuracy < 0 || accuracy > 2d)) return null;
        return mps;
    }
}
