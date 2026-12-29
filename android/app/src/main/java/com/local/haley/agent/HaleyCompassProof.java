package com.local.haley.agent;

/** Bounds shared by the current-heading voice read and Android live preview. */
final class HaleyCompassProof {
    private HaleyCompassProof() {}

    static boolean fresh(long acquired, long started, long now) {
        return acquired >= started && acquired <= now && now - acquired <= 2_000_000_000L;
    }

    static boolean vector(float[] vector) {
        if (vector == null || vector.length < 3) return false;
        int used = Math.min(4, vector.length);
        for (int i = 0; i < used; i++) if (!Float.isFinite(vector[i])) return false;
        double norm = 0;
        for (int i = 0; i < used; i++) norm += (double) vector[i] * vector[i];
        return norm <= 1.1 && (used == 3 || norm >= 0.9);
    }

    static boolean hasHorizontalDirection(float east, float north) {
        return Math.hypot(east, north) >= 0.25;
    }

    /** Clockwise turn to the target, negative when left is shorter. */
    static int turnTo(int heading, int target) {
        return Math.floorMod(target - heading + 180, 360) - 180;
    }

    static int roundedDegrees(double degrees) {
        return Math.floorMod((int) Math.round(degrees), 360);
    }
}
