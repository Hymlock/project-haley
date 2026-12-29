package com.local.haley.agent;

/**
 * The frozen feature extractor (WAKE-LOOP-DESIGN Part 2 item 2): the trained "Haley"
 * model's front end, exported once with its own pin and never patched. The starter set and the
 * active custom word's head are coded against this interface only; the PC tool delivers the export.
 * Implementations run on the CPU and keep nothing.
 */
interface HaleyWakeExtractor {
    /** The feature version (> 0). Features of another version are never mixed or trained on. */
    int version();

    /** SHA-256 of the model the features come from ("" when it has none): features of another model are never mixed. */
    default String modelHash() { return ""; }
    /** Length of every feature vector. */
    int dimensions();

    /**
     * Features of one clip of audio (16 kHz mono, [-1, 1]): [dimensions()] finite numbers, or
     * null when it cannot give them. The audio is not kept.
     */
    float[] features(float[] audio, int length);

    /** The detector's own score at the end of the clip last given to features() (NaN when it has none). */
    default float score() { return Float.NaN; }

    /** One completed frame's features while audio is run as a continuous stream. */
    interface Frames { void frame(float[] x); }
    /** Starts the continuous stream afresh (after a gap). */
    default void restart() { }
    /** Runs [audio] on as a continuous stream and gives every completed frame's features to [out]. False when it cannot. */
    default boolean stream(float[] audio, int length, Frames out) { return false; }
    /** Lets go of the model. */
    default void close() { }
}
