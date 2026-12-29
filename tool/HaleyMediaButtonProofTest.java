package com.privateagent.private_agent;

import static com.privateagent.private_agent.HaleyMediaButtonProof.Decision.*;

public final class HaleyMediaButtonProofTest {
    private static void check(String action, boolean on, String label, HaleyMediaButtonProof.Decision want) {
        var got = HaleyMediaButtonProof.decide(action, on, label);
        if (got != want) throw new AssertionError(action + " / " + label + ": " + got + ", expected " + want);
    }
    public static void main(String[] args) {
        check("repeat_one", true, "Repeat", DIRECTION_UNKNOWN);
        check("repeat_one", true, "Turn on Repeat All", DIRECTION_UNKNOWN);
        check("repeat_all", true, "Set repeat current track", DIRECTION_UNKNOWN);
        check("repeat_one", true, "Set repeat one", ASK);
        check("repeat_all", true, "Enable repeat queue", ASK);
        check("repeat_one", false, "Disable repeat one", ASK);
        check("repeat", false, "Turn off repeat one", ASK);
        check("repeat", false, "Enable repeat one", DIRECTION_UNKNOWN);
        check("repeat_one", true, "Repeat one is on", ALREADY);
        check("shuffle", true, "Shuffle on", DIRECTION_UNKNOWN);
        check("shuffle", true, "Enable shuffle", ASK);
        check("shuffle", false, "Stop shuffle mode", ASK);
        check("shuffle", true, "Turn off shuffle", DIRECTION_UNKNOWN);
        check("shuffle", true, "Shuffle is on", ALREADY);
        System.out.println("Media button direction and exact repeat checks passed");
    }
}
