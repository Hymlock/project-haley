package com.local.haley.agent;

/** The sphere on the wake card shows what the line beside it says. */
public final class HaleyOrbStateTest {
    static void is(HaleyOrbState want, String... lines) {
        for (String l : lines) if (HaleyOrbState.of(l) != want) throw new AssertionError(l + ": " + HaleyOrbState.of(l));
    }
    public static void main(String[] a) {
        is(HaleyOrbState.IDLE, null, "", "Say \"Haley\" to ask for more.", "Paused. I'm not listening. Pick one, or tap × to go on talking.", "Unlock your phone first.", "Ask me to make one.");
        is(HaleyOrbState.LISTENING, "Listening…", "Hearing you…", "Ready. Go ahead.", "Waking up, I'm listening…", "You can ask more.",
                "Listening...", "Listening. I didn't catch that, please say it again.", "Interrupted. I'm listening.",
                "I could not play that reply. I'm still listening.", "Ask for another, or say stop listening.");
        is(HaleyOrbState.THINKING, "Thinking…", "Getting the microphone ready…");
        is(HaleyOrbState.WORKING, "Working…", "Checking this table...", "Summarizing this document on your phone...");
        is(HaleyOrbState.SPEAKING, "Speaking. You can ask more.", "Playing. Say \"Haley\" to ask for more.");
        is(HaleyOrbState.PROBLEM, "The microphone is busy. Try again in a moment.", "I could not start listening.", "Offline voice is not installed in this build.",
                "Android muted the microphone. Check microphone access and try again.");
        if (HaleyOrbState.LISTENING.tone(0xFF00E5FF) != 0xFF00E5FF || HaleyOrbState.PROBLEM.tone(0xFF00E5FF) != 0xFFFFB347) throw new AssertionError("tones");
        // Moving only while she works; still, with no cue at all, at every other time.
        float[] bands = new float[3];
        for (HaleyOrbState s : HaleyOrbState.values()) {
            boolean works = s == HaleyOrbState.LISTENING || s == HaleyOrbState.THINKING || s == HaleyOrbState.WORKING || s == HaleyOrbState.SPEAKING;
            if (s.moves() != works || (s.said() == null) != (s == HaleyOrbState.IDLE)) throw new AssertionError("moves " + s);
            for (float clock = 0; clock < 20; clock += .37f) {
                s.cue(clock, 1, bands);
                for (float b : bands) if (b < 0 || b > .6f || !s.moves() && b != 0) throw new AssertionError("cue " + s + " " + b);
            }
        }
        HaleyOrbState.LISTENING.cue(1, 1, bands);
        if (!(bands[0] > 0) || bands[1] != 0 || bands[2] != 0) throw new AssertionError("listening cue");
        HaleyOrbState.SPEAKING.cue(1, 1, bands);
        if (!(bands[1] > 0) || bands[0] != 0) throw new AssertionError("speaking cue");
        HaleyOrbState.THINKING.cue(1, 0, bands);
        if (bands[2] != 0) throw new AssertionError("a change starts from nothing");
        System.out.println("HaleyOrbStateTest passed");
    }
}
