package com.local.haley.agent;

public final class HaleyCompassProofTest {
    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }
    public static void main(String[] args) {
        check(HaleyCompassProof.fresh(10, 10, 10));
        check(!HaleyCompassProof.fresh(9, 10, 11));
        check(!HaleyCompassProof.fresh(11, 10, 10));
        check(!HaleyCompassProof.fresh(10, 10, 2_000_000_011L));
        check(!HaleyCompassProof.vector(new float[]{Float.NaN, 0, 0, 1}));
        check(!HaleyCompassProof.vector(new float[]{0, 0, 0, 0}));
        check(!HaleyCompassProof.vector(new float[]{0, 0}));
        check(HaleyCompassProof.vector(new float[]{0, 0, 0, 1, Float.NaN}));
        check(!HaleyCompassProof.hasHorizontalDirection(0.07f, 0.01f));
        check(HaleyCompassProof.hasHorizontalDirection(0, 1));
        check(HaleyCompassProof.roundedDegrees(359.6) == 0);
        check(HaleyCompassProof.roundedDegrees(90) == 90);
        check(HaleyCompassProof.turnTo(90, 0) == -90);
        check(HaleyCompassProof.turnTo(270, 0) == 90);
        check(HaleyCompassProof.turnTo(180, 0) == -180);
        check(HaleyCompassProof.turnTo(359, 0) == 1);
        System.out.println("Compass freshness, health and wrap-around guards passed.");
    }
}
