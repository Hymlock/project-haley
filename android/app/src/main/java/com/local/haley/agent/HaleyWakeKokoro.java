package com.local.haley.agent;

import java.util.List;

/**
 * Kokoro as the starter set uses it (WAKE-LOOP-DESIGN Part 2 items 3 and 6): it renders silently
 * into memory, never through the speaker and never holding the playback lock. The app's Kokoro
 * is wired to this in a hook commit; the starter set only sees this interface.
 */
interface HaleyWakeKokoro {
    /** The voices it can render, in a stable order. */
    List<String> voices();

    /** [text] said by [voice] at [speed] (1 = normal), 16 kHz mono in memory; null when it cannot. */
    float[] render(String text, String voice, float speed);

    /** Asked before every clip: true when a wake or a reply needs the phone now, so rendering stops. */
    interface Yield { boolean now(); }
}
