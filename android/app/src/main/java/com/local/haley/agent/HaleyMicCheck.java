package com.local.haley.agent;

/**
 * Whether a microphone has carried any sound yet. Some phones (moto g play 2023) open the
 * call-style microphone, with the phone's own echo canceller, without an error and then give
 * only an even hiss from it. A quiet room looks much the same for a moment, so FLAT means only
 * "nothing yet"; HEARD is certain. Plain Java, tested on the PC.
 */
public final class HaleyMicCheck {
    public enum State { LISTENING, FLAT, HEARD }
    private static final int PART = 1600; // 100 ms at 16 kHz
    private final int parts;
    private State state = State.LISTENING;
    private double sum, low = Double.MAX_VALUE, high;
    private int filled, seen, peak;

    public HaleyMicCheck(int flatAfterMs) { parts = Math.max(1, flatAfterMs / 100); }

    public State add(short[] pcm, int n) {
        for (int i = 0; i < n && state != State.HEARD; i++) {
            sum += (double) pcm[i] * pcm[i];
            peak = Math.max(peak, Math.abs((int) pcm[i]));
            if (++filled < PART) continue;
            double level = Math.sqrt(sum / PART);
            sum = 0;
            filled = 0;
            low = Math.min(low, level);
            high = Math.max(high, level);
            seen++;
            // Speech, a door, a fan starting: well above the evenest part, and not a single click.
            if (high > 120 && high > 4 * Math.max(1, low)) state = State.HEARD;
            else if (state == State.LISTENING && seen >= parts && peak < 400) state = State.FLAT;
        }
        return state;
    }
}
