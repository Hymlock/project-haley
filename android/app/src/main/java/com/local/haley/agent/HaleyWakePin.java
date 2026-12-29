package com.local.haley.agent;

import java.util.Locale;

/**
 * What detector a record came from: kind (spotter, trained model or trained head), word ID,
 * model file hash, the exact threshold and the feature version. Every record carries the
 * pin's tag; records with another tag are never trained on or counted. Plain Java.
 */
final class HaleyWakePin {
    static final String SPOTTER = "spotter", TRAINED = "trained", HEAD = "head";

    final String detector, wordId, modelHash;
    final float threshold;
    final int featureVersion;

    HaleyWakePin(String detector, String wordId, String modelHash, float threshold, int featureVersion) {
        this.detector = detector == null ? "" : detector;
        this.wordId = wordId == null ? "" : wordId;
        this.modelHash = modelHash == null ? "" : modelHash;
        this.threshold = threshold;
        this.featureVersion = featureVersion;
    }

    /** The any-phrase spotter: yes/no only, no score, no threshold. */
    static HaleyWakePin spotter(String wordId) { return new HaleyWakePin(SPOTTER, wordId, "", Float.NaN, 0); }

    /** True when the detector gives a per-frame score against its threshold. */
    boolean scored() { return !SPOTTER.equals(detector); }

    boolean valid() {
        if (wordId.isEmpty()) return false;
        if (SPOTTER.equals(detector)) return true;
        if (!TRAINED.equals(detector) && !HEAD.equals(detector)) return false;
        return !modelHash.isEmpty() && Float.isFinite(threshold) && threshold > 0f && threshold <= 1f && featureVersion > 0;
    }

    String key() {
        return detector + "|" + wordId + "|" + modelHash + "|" + Integer.toHexString(Float.floatToIntBits(threshold))
                + "|" + featureVersion;
    }

    /** Short tag written on every record (hex only). */
    String tag() { return HaleyWakeWord.sha256(key()).substring(0, 12); }

    /** What the Training subsection shows as the version in use. */
    String version() {
        if (!scored()) return "spotter";
        return detector + " " + (modelHash.length() > 8 ? modelHash.substring(0, 8) : modelHash)
                + String.format(Locale.ROOT, " at %.2f", threshold);
    }

    @Override public boolean equals(Object other) {
        return other instanceof HaleyWakePin && ((HaleyWakePin) other).key().equals(key());
    }

    @Override public int hashCode() { return key().hashCode(); }
}
