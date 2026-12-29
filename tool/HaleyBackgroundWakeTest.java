package com.local.haley.agent;

import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;

/** Host-only synthetic checks. No Android runtime or audio input. */
public final class HaleyBackgroundWakeTest {
    private static void require(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
    public static void main(String[] args) throws Exception {
        int allowed = 0;
        for (int mask = 0; mask < 128; mask++) {
            boolean[] b = new boolean[7];
            for (int i = 0; i < 7; i++) b[i] = (mask & (1 << i)) != 0;
            boolean actual = HaleyWakeGate.allowed(b[0], b[1], b[2], b[3], b[4], b[5], b[6]);
            boolean expected = mask == ((1 << 1) | (1 << 2) | (1 << 3) | (1 << 6));
            require(actual == expected, "gate mask " + mask);
            if (actual) allowed++;
        }
        require(allowed == 1, "only unlocked, interactive, permitted selected assistant may run");
        Object first = new Object();
        Object second = new Object();
        require(HaleyMicLease.acquire(first), "initial owner");
        require(!HaleyMicLease.acquire(first), "same owner cannot open a second mic");
        HaleyMicLease.release(second);

        require(HaleyMicLease.busy(), "wrong owner must not release recorder");
        require(!HaleyMicLease.acquire(second), "handoff must wait for recorder close");
        HaleyMicLease.release(first);
        require(HaleyMicLease.acquire(second), "new session after old recorder close");
        HaleyMicLease.release(first);
        require(HaleyMicLease.busy(), "late old callback cannot release new owner");
        HaleyMicLease.release(second);

        String originalToken = new String("owner-tap");
        String binderCopy = new String(originalToken);
        require(HaleyMicLease.acquire(originalToken), "original tap token owns mic");
        HaleyMicLease.release(binderCopy);
        require(HaleyMicLease.busy(), "parcel copy is not the original lease owner");
        HaleyMicLease.release(originalToken);
        require(!HaleyMicLease.busy(), "release with retained original token");

        AtomicInteger inside = new AtomicInteger();
        AtomicInteger failures = new AtomicInteger();
        CountDownLatch begin = new CountDownLatch(1);
        Thread[] threads = new Thread[16];
        for (int i = 0; i < threads.length; i++) {
            threads[i] = new Thread(() -> {
                Object owner = new Object();
                try { begin.await(); } catch (InterruptedException e) { throw new AssertionError(e); }
                for (int j = 0; j < 5000; j++) {
                    if (!HaleyMicLease.acquire(owner)) continue;
                    if (inside.incrementAndGet() != 1) failures.incrementAndGet();
                    Thread.yield();
                    inside.decrementAndGet();
                    HaleyMicLease.release(owner);
                }
            });
            threads[i].start();
        }
        begin.countDown();
        for (Thread thread : threads) thread.join();
        require(failures.get() == 0 && !HaleyMicLease.busy(), "concurrent mic exclusion");
        System.out.println("PASS: 128 wake gate states; lease ownership/stale release; 80,000 concurrent acquisition attempts");
    }
}
