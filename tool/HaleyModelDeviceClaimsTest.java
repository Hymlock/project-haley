package com.local.haley.agent;

public final class HaleyModelDeviceClaimsTest {
    public static void main(String[] args) {
        expect("what is my media volume", "It is sixty.", true);
        expect("answer this", "Your phone is offline.", true);
        expect("battery charging rate", "It's averaging 18 watts.", true);
        expect("outside temperature in Boston", "It is 14 degrees in Boston.", false);
        expect("battery chemistry", "Lithium compounds store energy.", false);
    }
    static void expect(String question, String reply, boolean expected) {
        if (HaleyModelDeviceClaims.unverifiedDeviceClaim(question, reply) != expected) throw new AssertionError(question);
    }
}
