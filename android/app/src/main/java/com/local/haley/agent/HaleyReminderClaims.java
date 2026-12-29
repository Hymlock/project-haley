package com.local.haley.agent;

import java.util.function.LongPredicate;

/** A single dispatch reservation for both proactive reminder engines. Stores no reminder content. */
final class HaleyReminderClaims {
    static final long COOLDOWN = 15 * 60_000L;
    private static final long HOLD = 120_000L;
    private long serial, ticket, heldUntil, coolingUntil;

    synchronized long begin(long elapsed, long wall, long persistedWall, LongPredicate persist) {
        if ((ticket != 0 && elapsed < heldUntil) || elapsed < coolingUntil
                || (persistedWall > 0 && persistedWall <= wall && wall - persistedWall < COOLDOWN)) {
            return 0;
        }
        // Reserve durably before dispatch. A crash/unknown outcome must not repeat the effect.
        if (wall <= 0 || !persist.test(wall)) return 0;
        ticket = ++serial;
        heldUntil = elapsed + HOLD;
        coolingUntil = elapsed + COOLDOWN;
        return ticket;
    }

    synchronized boolean finish(long exact, boolean attempted, LongPredicate persist) {
        if (exact == 0 || exact != ticket) return false;
        ticket = 0;
        if (!attempted && persist.test(0L)) coolingUntil = 0;
        return true;
    }
}
