package com.local.haley.agent;

/** Local display state, separate from the monotonic total the historical recorder uses. */
final class HaleyStepDisplayCounter {
    private double shown;
    private volatile long notBefore;
    private boolean waitingForOrigin;

    // The caller serializes read/reset with the preferences and recorder lock.
    void reset(long time) {
        shown = 0;
        notBefore = time;
        waitingForOrigin = false;
    }

    // Stationary phones need not emit a new on-change sample on demand.
    void awaitOrigin(long time) {
        reset(time);
        waitingForOrigin = true;
    }

    boolean waitingForOrigin() { return waitingForOrigin; }

    boolean current(long time) {
        return time >= notBefore;
    }

    Double read(double total, double origin, long time) {
        if (!current(time) || !Double.isFinite(total)) return null;
        if (waitingForOrigin) return 0.0;
        // A batch may filter steps previously displayed; wait for genuinely new steps.
        return shown = Math.max(shown, total - origin);
    }

    static double accumulated(double raw, double previous, double total, int boot, int previousBoot) {
        if (total < 0) return 0;
        return total + delta(raw, previous, boot, previousBoot);
    }

    static Double storedOrigin(Object value) {
        if (!(value instanceof String text)) return null;
        try {
            double origin = Double.parseDouble(text);
            return Double.isFinite(origin) && origin >= 0 ? origin : null;
        } catch (NumberFormatException unreadable) {
            return null;
        }
    }

    /** An older implicit origin is ambiguous; a previously explicit good one
     * is preserved. A pending reset always takes precedence. */
    static boolean needsStoredOrigin(boolean versioned, Object value, boolean pending) {
        return !pending && (value == null ? !versioned : storedOrigin(value) == null);
    }

    static boolean currentRaw(long at, long enabledAt, long lastAt) {
        return at > 0 && at >= enabledAt && at >= lastAt;
    }

    static double delta(double raw, double previous, int boot, int previousBoot) {
        if (previous < 0) return 0; // re-enabling starts from the current chip reading
        boolean restarted = boot > 0 && previousBoot > 0 && boot != previousBoot;
        return restarted || raw < previous ? raw : raw - previous;
    }
}
