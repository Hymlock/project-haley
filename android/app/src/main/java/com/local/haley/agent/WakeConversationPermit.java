package com.local.haley.agent;

import java.util.UUID;

/** In-memory, staged capability. Neither a launch action nor an extra alone can mint it. */
public final class WakeConversationPermit {
    static final WakeConversationPermit INSTANCE = new WakeConversationPermit();
    static final long LIFETIME_MS = 12000;
    static final String EXTRA = "com.local.haley.private.WAKE_HANDOFF";
    private String session, activity;
    private long expiry;

    synchronized String issue(long now) {
        clear();
        expiry = now + LIFETIME_MS;
        return session = UUID.randomUUID().toString();
    }
    synchronized String forward(String key, long now) {
        if (session == null || !session.equals(key) || now >= expiry) return null;
        session = null;
        return activity = UUID.randomUUID().toString();
    }
    synchronized boolean valid(String key, long now) {
        return activity != null && activity.equals(key) && now < expiry;
    }
    synchronized boolean consume(String key, long now) {
        if (!valid(key, now)) return false;
        clear();
        return true;
    }
    synchronized void clear() { session = activity = null; expiry = 0; }
}
