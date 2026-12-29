package com.local.haley.agent.models;

import java.util.ArrayDeque;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * Health per provider, model and capability, so a hop that is down is skipped without a call.
 * Open after two outages in a minute or one rate limit; skipped for 2, then 5, then 15 minutes.
 * A rejected key closes the whole provider until the owner enters a new one.
 */
public final class Breakers {
    private static final long WINDOW_MS = 60_000;
    private static final long[] OPEN_MS = {2 * 60_000L, 5 * 60_000L, 15 * 60_000L};

    private static final class State {
        final ArrayDeque<Long> failures = new ArrayDeque<>();
        long openUntil;
        int opens;
    }

    private final Map<String, State> states = new HashMap<>();
    private final Set<String> rejectedKeys = new HashSet<>();

    private static String key(Hop hop, Capability c) { return hop.id() + "#" + c; }

    public boolean closed(Hop hop, Capability c, long now) {
        if (hop.phone) return true;
        if (rejectedKeys.contains(hop.provider)) return false;
        State s = states.get(key(hop, c));
        return s == null || now >= s.openUntil;
    }

    public void failed(Hop hop, Capability c, ErrorClass why, long now) {
        if (hop.phone || !why.outage()) return;
        if (why == ErrorClass.AUTH) { rejectedKeys.add(hop.provider); return; }
        State s = states.computeIfAbsent(key(hop, c), k -> new State());
        s.failures.addLast(now);
        while (!s.failures.isEmpty() && now - s.failures.peekFirst() > WINDOW_MS) s.failures.removeFirst();
        if (why == ErrorClass.RATE_LIMIT || s.failures.size() >= 2) {
            s.openUntil = now + OPEN_MS[Math.min(s.opens, OPEN_MS.length - 1)];
            s.opens++;
            s.failures.clear();
        }
    }

    /** Only a real answer closes a breaker for good; a model list does not count. */
    public void answered(Hop hop, Capability c) {
        if (!hop.phone) states.remove(key(hop, c));
    }

    /** The owner entered a new key for this provider. */
    public void newKey(String provider) { rejectedKeys.remove(provider); }

    public boolean keyRejected(String provider) { return rejectedKeys.contains(provider); }
}
