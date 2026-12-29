package com.local.haley.agent;

/**
 * The numbers the Training subsection shows for the active word: wakes she took, wakes you had
 * to repeat, false wakes per eligible listening hour with an exact Poisson 95% upper bound,
 * and "wake success" (estimated). Below the minimum data it reports nothing rather than a
 * perfect score. Plain Java.
 */
final class HaleyWakeStats {
    static final int MIN_WAKES = 20;
    static final double MIN_HOURS = 1.0;

    final int wakes, repeats, falseWakes;
    /** Every wake she took, and of those: checker-confirmed real ones and ones nothing certain is known about. */
    final int all, real, unknown;
    final double eligibleHours;

    HaleyWakeStats(int wakes, int repeats, int falseWakes, double eligibleHours) {
        this(wakes, repeats, falseWakes, eligibleHours, wakes, 0, wakes - falseWakes);
    }

    HaleyWakeStats(int wakes, int repeats, int falseWakes, double eligibleHours, int all, int real, int unknown) {
        this.wakes = wakes; this.repeats = repeats; this.falseWakes = falseWakes; this.eligibleHours = eligibleHours;
        this.all = all; this.real = real; this.unknown = unknown;
    }

    boolean successKnown() { return wakes >= MIN_WAKES; }
    /** Share of eligible wakes with no detected repeat; NaN below the minimum. */
    double success() { return successKnown() ? (wakes - repeats) / (double) wakes : Double.NaN; }
    boolean rateKnown() { return eligibleHours >= MIN_HOURS; }
    double rate() { return rateKnown() ? falseWakes / eligibleHours : Double.NaN; }
    double rateUpper() { return rateKnown() ? poissonUpper(falseWakes, 0.05) / eligibleHours : Double.NaN; }

    /**
     * Counts for one pin tag from a store's ledgers, plus what is still in memory. A null [tag]
     * means the detector of the newest record (a store that is resting has no pin of its own).
     */
    static HaleyWakeStats from(HaleyWakeLedger ledger, String tag, long pendingEligibleMs) {
        int wakes = 0, repeats = 0, falseWakes = 0, all = 0, real = 0, unknown = 0;
        java.util.List<String[]> episodes = ledger.rows(HaleyWakeLedger.EPISODES);
        if (tag == null) tag = episodes.isEmpty() ? "" : episodes.get(episodes.size() - 1)[0];
        for (String[] r : episodes) {
            if (r.length < 9 || !r[0].equals(tag)) continue;
            all++;
            if ("1".equals(r[8])) real++;
            if ("-1".equals(r[8])) unknown++;
            if (!"1".equals(r[2])) continue;
            wakes++;
            if ("1".equals(r[3])) repeats++;
            if ("0".equals(r[8])) falseWakes++;
        }
        long ms = Math.max(0, pendingEligibleMs);
        for (String[] r : ledger.rows(HaleyWakeLedger.HOURS)) {
            if (r.length < 3 || !r[1].equals(tag)) continue;
            try { ms += Math.max(0, Long.parseLong(r[2])); } catch (NumberFormatException damaged) { /* skipped */ }
        }
        return new HaleyWakeStats(wakes, repeats, falseWakes, ms / 3_600_000.0, all, real, unknown);
    }

    /** The rate whose chance of [k] or fewer events is [alpha] (one-sided upper bound). */
    static double poissonUpper(int k, double alpha) {
        double lo = 0, hi = k + 10 + 10 * Math.sqrt(k + 1.0);
        for (int i = 0; i < 200; i++) {
            double mid = (lo + hi) / 2;
            if (poissonCdf(k, mid) > alpha) lo = mid; else hi = mid;
        }
        return (lo + hi) / 2;
    }

    static double poissonCdf(int k, double lambda) {
        if (lambda <= 0) return 1;
        double logTerm = -lambda, logSum = logTerm; // in logs, so large counts do not underflow
        for (int i = 1; i <= k; i++) {
            logTerm += Math.log(lambda / i);
            double top = Math.max(logSum, logTerm);
            logSum = top + Math.log(Math.exp(logSum - top) + Math.exp(logTerm - top));
        }
        return Math.min(1, Math.exp(logSum));
    }
}
