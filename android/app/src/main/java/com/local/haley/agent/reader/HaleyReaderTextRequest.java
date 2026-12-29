package com.local.haley.agent.reader;

import java.util.function.BooleanSupplier;

/** One pending selected-source read across both Flutter engines, with no text stored. */
final class HaleyReaderTextRequest {
    private static final long MAX_MS = 60_000;
    private long serial, pending, until;
    private BooleanSupplier sameSource;

    synchronized long begin(long now) {
        pending = ++serial;
        sameSource = null;
        until = now + MAX_MS;
        return pending;
    }

    synchronized boolean pending(long now) { return pending != 0 && now < until; }

    synchronized boolean active(long ticket, long now) {
        return ticket != 0 && ticket == pending && now < until;
    }

    synchronized boolean bind(long ticket, long now, BooleanSupplier current) {
        if (!active(ticket, now) || current == null) return false;
        sameSource = current;
        return true;
    }

    synchronized boolean claim(Long ticket, long now) {
        if (ticket == null || ticket == 0 || ticket != pending) return false;
        try {
            return now < until && (sameSource == null || sameSource.getAsBoolean());
        } catch (RuntimeException unavailable) {
            return false;
        } finally {
            pending = 0;
            sameSource = null;
        }
    }

    synchronized void release(Long ticket) {
        if (ticket != null && ticket == pending) {
            pending = 0;
            sameSource = null;
        }
    }

    synchronized boolean cancel(long now) {
        boolean live = pending != 0 && now < until;
        pending = 0;
        sameSource = null;
        return live;
    }
}