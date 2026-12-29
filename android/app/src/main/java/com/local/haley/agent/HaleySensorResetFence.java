package com.local.haley.agent;

import java.io.IOException;
import java.security.GeneralSecurityException;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.BooleanSupplier;
import java.util.function.Supplier;

/** A process-wide, stream-scoped cut in Android's monotonic acquisition clock. */
final class HaleySensorResetFence {
    private final ConcurrentHashMap<String, Long> boundaries = new ConcurrentHashMap<>();
    private final long processStart;

    HaleySensorResetFence(long processStart) { this.processStart = processStart; }

    @FunctionalInterface interface Prepare<T> {
        T run() throws IOException, GeneralSecurityException;
    }
    @FunctionalInterface interface Effect<T> {
        String run(T prepared) throws IOException, GeneralSecurityException;
    }

    /** Sensor mutations require both the credential lock and visible keyguard to be clear. */
    static boolean mutationAllowed(boolean deviceLocked, boolean keyguardShowing) {
        return !deviceLocked && !keyguardShowing;
    }

    /** Opening or migrating the store can take time. Neither a stale owner
     * approval nor a replaced Bluetooth selection should survive that wait. */
    static <T> String afterPreparation(BooleanSupplier unlocked, Supplier<String> selected, String expected,
                                       Prepare<T> prepare, Effect<T> effect)
            throws IOException, GeneralSecurityException {
        if (!unlocked.getAsBoolean()) return "locked";
        if (selected != null && !Objects.equals(expected, selected.get())) return "changed";
        T prepared = prepare.run();
        if (!unlocked.getAsBoolean()) return "locked";
        if (selected != null && !Objects.equals(expected, selected.get())) return "changed";
        return effect.run(prepared);
    }

    long reset(String key, long nanos) { return boundaries.merge(key, nanos, Math::max); }

    boolean isAt(String key, long nanos) { return boundaries.getOrDefault(key, processStart) == nanos; }

    java.util.Map<String, Object> currentColumns(java.util.Map<?, ?> captured, long acquiredNanos) {
        java.util.Map<String, Object> kept = new java.util.LinkedHashMap<>();
        for (java.util.Map.Entry<?, ?> cell : captured.entrySet()) {
            if (!(cell.getKey() instanceof String)) continue;
            String key = (String) cell.getKey();
            if (key.equals("t") || key.equals("earlier") || accepts(key, acquiredNanos)) {
                kept.put(key, cell.getValue());
            }
        }
        return kept;
    }

    boolean accepts(String key, long acquiredNanos) {
        return acquiredNanos >= boundaries.getOrDefault(key, processStart);
    }
}
