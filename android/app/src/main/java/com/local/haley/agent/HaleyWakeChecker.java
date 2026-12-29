package com.local.haley.agent;

/**
 * The checker (WAKE-LOOP-DESIGN Part 3): a separate, frozen copy of the any-phrase spotter set to
 * the active word, run on the loop's own ring and never on the live detector. A one-way filter:
 * agreement strengthens a label; no hit or an error is unknown, never false.
 */
interface HaleyWakeChecker {
    /**
     * Measured on this PC before it labels anything (tool/wake-learning/checker.py; the held-out
     * Kokoro clips, the phone's spotter settings for "Haley", the ring as the loop cuts it: the
     * 2.5 s before the wake and TAIL_MS after it). It agreed with 74 of 108 real "Haley" (69 of
     * the 93 the detector took, 5 of the 15 under its line) and with 3 of 288 near names. On a
     * ring that ends at the wake itself it agreed with only 37 of 108, so the tail is needed.
     */
    double RECALL = 74 / 108.0, FALSE_AGREE = 3 / 288.0;
    int RING_MS = 2500, TAIL_MS = 500;

    /** HaleyWakeWatcher.CHECKER_AGREE, CHECKER_NO or CHECKER_ERROR for [audio] (16 kHz mono, not kept). */
    int check(float[] audio, int length);
}
