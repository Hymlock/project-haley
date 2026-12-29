package com.local.haley.agent;

public class HaleyWakeListeningProofTest {
    private static void check(String expected, boolean wanted, boolean paused, boolean allowed,
                              boolean running, boolean activeLease, long sample, long now) {
        String out = HaleyWakeListeningProof.phase(wanted, paused, allowed, running, activeLease, sample, now);
        if (!expected.equals(out)) throw new AssertionError(out);
    }
    public static void main(String[] args) {
        check("OFF", false, false, true, true, true, 9, 10);
        check("PAUSED", true, true, true, true, true, 9, 10);
        check("BLOCKED", true, false, false, true, true, 9, 10);
        check("NOT_RUNNING", true, false, true, false, true, 9, 10);
        check("WAITING", true, false, true, true, false, 9, 10);
        check("WAITING", true, false, true, true, true, 9, 800);
        check("WAITING", true, false, true, true, true, 11, 10);
        check("LISTENING", true, false, true, true, true, 9, 10);
        checkStart("receiving audio for the wake phrase", "LISTENING");
        checkStart("isn't receiving audio yet", "WAITING");
        checkStart("still paused", "PAUSED");
        checkStart("Android isn't letting", "BLOCKED");
        checkStart("isn't listening yet", "NOT_RUNNING");
        checkStart("isn't listening yet", "OFF");
        checkStart("couldn't verify", "UNRECOGNIZED");
        System.out.println("Wake listening phase guards and start replies passed.");
    }

    private static void checkStart(String expected, String phase) {
        String result = HaleyWakeListeningProof.startReply(phase);
        if (!result.contains(expected)) throw new AssertionError(result);
        if (!phase.equals("LISTENING") && result.contains("I'm receiving audio")) throw new AssertionError(result);
    }
}
