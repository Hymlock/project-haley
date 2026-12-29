package com.local.haley.agent;

import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;

/** How her shell stands can be read while a reconnect is held up (HaleyShellState, the production class). */
public final class HaleyShellStateTest {
    private static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }

    public static void main(String[] args) throws Exception {
        HaleyShellState s = new HaleyShellState();
        check(!s.connected(() -> false) && !s.connecting(), "starts disconnected");
        CountDownLatch began = new CountDownLatch(1), finish = new CountDownLatch(1);
        Thread slow = new Thread(() -> s.connect(() -> {
            began.countDown();
            try { finish.await(); } catch (InterruptedException e) { return false; }
            return true;
        }));
        slow.start();
        began.await();
        long t = System.nanoTime();
        for (int i = 0; i < 1000; i++) check(!s.connected(() -> { throw new AssertionError("asked the connection while it was held"); }), "last known answer");
        check(s.connecting(), "says it is connecting");
        check(System.nanoTime() - t < 500_000_000L, "a read never waits");
        AtomicInteger together = new AtomicInteger();
        Thread second = new Thread(() -> s.connect(() -> { together.set(finish.getCount() == 0 ? 1 : -1); return true; }));
        second.start();
        finish.countDown();
        slow.join(); second.join();
        check(together.get() == 1, "one attempt at a time");
        check(s.connected(() -> true) && !s.connecting(), "connected afterwards");
        try { s.connect(() -> { throw new IllegalStateException(); }); } catch (IllegalStateException expected) { }
        check(!s.connecting(), "a failed attempt lets go");
        for (HaleyShellState.Why w : HaleyShellState.Why.values())
            check(w.mayRestartWireless() == (w == HaleyShellState.Why.RECONNECT), "only Reconnect restarts Wireless debugging: " + w);
        System.out.println("HaleyShellStateTest passed");
    }
}
