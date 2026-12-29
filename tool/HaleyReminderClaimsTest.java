package com.local.haley.agent;

import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicLong;

final class HaleyReminderClaimsTest {
    private static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    public static void main(String[] args) throws Exception {
        final long wall = 10_000_000L;
        final HaleyReminderClaims gate = new HaleyReminderClaims();
        final AtomicLong disk = new AtomicLong();
        final java.util.function.LongPredicate persist = at -> { disk.set(at); return true; };
        final CountDownLatch ready = new CountDownLatch(2), go = new CountDownLatch(1);
        final long[] result = new long[2];
        Thread[] threads = new Thread[2];
        for (int i = 0; i < threads.length; i++) {
            final int route = i;
            threads[i] = new Thread(() -> {
                ready.countDown();
                try { go.await(); } catch (InterruptedException e) { throw new AssertionError(e); }
                result[route] = gate.begin(500L, wall, disk.get(), persist);
            });
            threads[i].start();
        }
        ready.await();
        go.countDown();
        for (Thread t : threads) t.join();
        check((result[0] == 0) != (result[1] == 0), "only one of the two engines dispatches");
        long initial = Math.max(result[0], result[1]);
        check(disk.get() == wall, "reservation durable before dispatch");
        check(new HaleyReminderClaims().begin(10L, wall+15L, disk.get(), persist) == 0,
              "uncertain delivery survives app process restart");
        check(!gate.finish(initial+1, false, persist), "unrelated finish cannot roll it back");
        check(gate.finish(initial, false, persist) && disk.get() == 0L,
              "known no-effect releases exact claim");
        long second = gate.begin(501L, wall+10L, 0L, persist);
        check(second != 0 && second != initial, "retry after known no-effect");
        check(!gate.finish(initial, false, persist), "late finish cannot release newer ticket");
        check(gate.finish(second, true, persist), "accepted dispatch settles");
        check(gate.begin(502L, wall+11L, disk.get(), persist) == 0L,
              "accepted dispatch cools down on both routes");
        check(gate.begin(503L, wall-50L, disk.get(), persist) == 0L,
              "live monotonic cooldown survives clock being set backwards");
        check(gate.begin(502L+HaleyReminderClaims.COOLDOWN, wall+20L, 0L, at -> false) == 0L,
              "failed durable reservation is not permission");
        check(gate.begin(502L+HaleyReminderClaims.COOLDOWN, wall+20L, wall+300L, persist) > 0,
              "expired claim does not silence reminders after a backwards wall clock");
        System.out.println("12 shared reminder dispatch assertions passed");
    }
}
