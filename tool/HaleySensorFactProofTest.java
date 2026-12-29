package com.local.haley.agent;

public final class HaleySensorFactProofTest {
    private static void check(boolean ok) { if (!ok) throw new AssertionError(); }

    public static void main(String[] args) {
        HaleySensorResetFence fence = new HaleySensorResetFence(1_000L);
        check(fence.accepts("pressure_hpa", 1_010L));
        check(HaleySensorFactProof.scalar("pressure_hpa", new float[]{1013.25f}));
        fence.reset("pressure_hpa", 1_020L);
        check(!fence.accepts("pressure_hpa", 1_010L));
        check(fence.accepts("pressure_hpa", 1_021L));
        check(fence.accepts("light_lux", 1_010L));
        check(!HaleySensorFactProof.scalar("pressure_hpa", new float[]{0}));
        check(!HaleySensorFactProof.scalar("light_lux", new float[]{-1}));
        check(HaleySensorFactProof.scalar("light_lux", new float[]{0}));
        check(HaleySensorFactProof.scalar("room_c", new float[]{-15f}));
        check(!HaleySensorFactProof.scalar("room_c", new float[]{-300f}));
        check(!HaleySensorFactProof.scalar("room_c", new float[]{Float.NaN}));
        check(!HaleySensorFactProof.scalar("room_c", new float[0]));
        System.out.println("Scalar fact validity and isolated reset fences passed.");
    }
}
