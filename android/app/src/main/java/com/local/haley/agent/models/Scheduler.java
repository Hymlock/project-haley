package com.local.haley.agent.models;

/**
 * The one clock and the one thread a turn lives on. Every callback into a {@link Turn}
 * (transport events, timers, policy changes) is made on this scheduler, so a turn needs no locks
 * and a test can run it with a pretend clock.
 */
public interface Scheduler {
    /** Monotonic milliseconds. */
    long now();
    /** Runs {@code task} after {@code delayMs}; the returned handle cancels it. */
    Runnable after(long delayMs, Runnable task);
}
