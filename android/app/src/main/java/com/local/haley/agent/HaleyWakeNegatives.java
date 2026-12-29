package com.local.haley.agent;

/**
 * The small bundled set of negative features (ordinary speech, TV, music and noise), computed on
 * the PC with the same frozen extractor, features only (WAKE-LOOP-DESIGN Part 2 item 3; the PC
 * tool delivers it). Every row names its source (a recording or speaker) so the sealed test set can
 * keep whole sources apart from training.
 */
interface HaleyWakeNegatives {
    /** The extractor feature version these were computed with. */
    int version();

    int dimensions();

    int count();

    /** Row [i]'s features. */
    float[] features(int i);

    /** Row [i]'s source group (stable across builds of the set). */
    int source(int i);
}
