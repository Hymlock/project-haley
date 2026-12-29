package com.local.haley.agent;

import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;

/** The existing local inference slot: opportunistic work must yield to queued model users. */
final class HaleyModelSlot {
    private final ReentrantLock lock = new ReentrantLock(true);

    boolean claim(long timeoutMs) {
        // Do not use the untimed tryLock(): it can jump ahead of a waiting media job.
        if (lock.isHeldByCurrentThread()) return false;
        try {
            return lock.tryLock(timeoutMs, TimeUnit.MILLISECONDS);
        } catch (InterruptedException stop) {
            Thread.currentThread().interrupt();
            return false;
        }
    }

    boolean busy() { return lock.isLocked() || lock.hasQueuedThreads(); }

    /** When a model call last let the slot go : a load and the route that follows
     *  it are two calls with a short gap between them, which is not the end of the work. System.nanoTime(). */
    volatile long releasedAt;

    void release() { releasedAt = System.nanoTime(); lock.unlock(); }
}
