package com.local.haley.agent;

/** Ties a transient voice measurement and a later confirmation to one capture. Caller holds the voice lock. */
final class HaleyVoiceSampleFence {
    private long generation, published;
    private boolean settled;

    long begin() {
        published = 0;
        settled = false;
        return ++generation;
    }

    long generation() { return generation; }

    boolean current(long captured) { return captured != 0 && captured == generation; }

    boolean publish(long captured) {
        if (!current(captured)) return false;
        published = captured;
        return true;
    }

    long receipt() { return published; }

    boolean confirm(long captured) {
        if (settled || !current(captured) || captured != published) return false;
        settled = true;
        return true;
    }
}