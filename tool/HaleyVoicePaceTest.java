package com.local.haley.agent;

public final class HaleyVoicePaceTest {
    private static void eq(int expected, int actual) {
        if (expected != actual) throw new AssertionError(expected + " != " + actual);
    }
    public static void main(String[] args) {
        eq(90, HaleyVoicePace.next(100, "slower"));
        eq(110, HaleyVoicePace.next(100, "faster"));
        eq(70, HaleyVoicePace.next(70, "slower"));
        eq(130, HaleyVoicePace.next(130, "faster"));
        eq(100, HaleyVoicePace.next(70, "normal"));
        eq(-1, HaleyVoicePace.next(100, "unknown"));
        System.out.println("Voice pace bounds and reset passed.");
    }
}
