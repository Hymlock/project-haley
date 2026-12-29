package com.local.haley.agent;

import java.util.Objects;

/** Catch-up follows the durable journal, not the time Android posted a notification. */
public final class HaleyDigestOrder {
    private HaleyDigestOrder() {}

    public static boolean includes(long posted, long order, long cutoff, long since,
                                   long until, boolean inclusive, boolean catchUp, Long afterOrder) {
        if (posted < cutoff) return false;
        if (afterOrder != null) return order > afterOrder;
        // A newly sealed notice may post after Dart begins the request but
        // before this snapshot. If we mark its order, this snapshot must read it.
        return (posted <= until || (catchUp && order > 0)) &&
                (posted > since || (inclusive && posted == since));
    }

    public static long next(long lastConsumed, long highestSaved) {
        return Math.incrementExact(Math.max(lastConsumed, highestSaved));
    }

    public static boolean mayConsume(Long expected, Long actual, long through, long highestSaved) {
        return Objects.equals(expected, actual) && through >= (actual == null ? 0 : actual)
                && through <= highestSaved;
    }
}
