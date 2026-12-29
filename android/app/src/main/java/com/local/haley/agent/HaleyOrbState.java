package com.local.haley.agent;

/**
 * What Haley is doing, in the colour and pace of the sphere on her main screen (the same table as
 * _tone in lib/widgets/jarvis_hud_widget.dart). Plain Java: tool/HaleyOrbStateTest.java.
 */
public enum HaleyOrbState {
    IDLE(0xFF929AFF, .76f, 1f), LISTENING(0, 0f, 2.4f), THINKING(0xFFD28AFF, .9f, 5f),
    WORKING(0xFF6DFFB6, .85f, 3.5f), SPEAKING(0xFFFFDA83, .92f, 2f), PROBLEM(0xFFFFB347, 1f, .55f);

    final int hue;
    final float share, speed;

    HaleyOrbState(int hue, float share, float speed) { this.hue = hue; this.share = share; this.speed = speed; }

    /** The owner's colour drawn toward this state's own. */
    public int tone(int accent) { return mix(accent, hue, share); }

    /** Owner, Dec 13: she moves to show that she is working, and is completely still at every other time. */
    public boolean moves() { return this != IDLE && this != PROBLEM; }

    /**
     * What tells the moving states apart beyond colour and pace, as the sphere's three bands: she
     * swells slowly while listening, her ring ripples while thinking and waves while speaking.
     * All calm, and nothing at all where she is still. [arrived] is 0 to 1 through a change.
     */
    void cue(float clock, float arrived, float[] bands) {
        bands[0] = this == LISTENING ? arrived * (.35f + .25f * (float) Math.sin(.9 * clock)) : 0;
        bands[1] = this == SPEAKING ? arrived * (.3f + .2f * (float) Math.sin(1.7 * clock)) : 0;
        bands[2] = this == THINKING ? arrived * .6f : 0;
    }

    /** One word for a screen reader; nothing at rest, where the line beside her says it all. */
    public String said() {
        return switch (this) {
            case LISTENING -> "Listening";
            case THINKING -> "Thinking";
            case WORKING -> "Working";
            case SPEAKING -> "Speaking";
            case PROBLEM -> "Problem";
            case IDLE -> null;
        };
    }

    static int mix(int from, int to, float share) {
        int out = 0xFF;
        for (int shift = 16; shift >= 0; shift -= 8) {
            int a = from >> shift & 0xFF, b = to >> shift & 0xFF;
            out = out << 8 | Math.round(a + (b - a) * share);
        }
        return out;
    }

    /** The state behind the line her card shows, so the two can never say different things. */
    public static HaleyOrbState of(String line) {
        if (line == null || line.isEmpty()) return IDLE;
        String s = line.toLowerCase(java.util.Locale.ROOT);
        if (s.startsWith("paused") || s.startsWith("say \"haley\"") || s.startsWith("unlock")) return IDLE;
        // The voice engine writes three dots, the card one sign; both mean the microphone is hers now.
        if (s.startsWith("listening") || s.contains("i'm listening") || s.contains("still listening") || s.contains("say stop listening")) return LISTENING;
        if (s.startsWith("speaking") || s.startsWith("playing")) return SPEAKING;
        if (s.contains("could not") || s.contains("cannot") || s.contains("is busy") || s.contains("muted")
                || s.contains("is not installed") || s.contains("is using the microphone") || s.contains("microphone access")) return PROBLEM;
        if (s.contains("listening…") || s.startsWith("hearing") || s.contains("go ahead") || s.startsWith("you can ask")) return LISTENING;
        if (s.startsWith("thinking") || s.startsWith("getting")) return THINKING;
        return s.endsWith("…") || s.endsWith("...") ? WORKING : IDLE;
    }
}
