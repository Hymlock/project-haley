package com.local.haley.agent;

import java.util.Map;

/** Pure decision on a full recognizer language distribution, before any pair-only normalization.
 * No engine, new model, persistence or thresholds are wired by this class. */
public final class HaleyLanguagePairDecision {
    private HaleyLanguagePairDecision() {}

    /** Null means abstain. Thresholds must be selected with handset evidence, not inferred here. */
    public static String choose(Map<String, Double> full, boolean complete,
                                String one, String two, double floor, double margin) {
        if (!complete || full == null || full.size() < 3 || one == null || two == null
                || one.equals(two) || !full.containsKey(one) || !full.containsKey(two)
                || !Double.isFinite(floor) || !Double.isFinite(margin)
                || floor <= 0 || floor > 1 || margin <= 0 || margin > 1) return null;
        String best = null;
        double top = -1, second = -1, total = 0;
        for (var entry : full.entrySet()) {
            Double value = entry.getValue();
            if (entry.getKey() == null || entry.getKey().isBlank() || value == null
                    || !Double.isFinite(value) || value < 0 || value > 1) return null;
            total += value;
            if (value > top) {
                second = top;
                top = value;
                best = entry.getKey();
            } else if (value > second) {
                second = value;
            }
        }
        if (Math.abs(total - 1) > .01 || top < floor || top - second < margin
                || !(one.equals(best) || two.equals(best))) return null;
        return best;
    }
}
