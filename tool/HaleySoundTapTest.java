package com.local.haley.agent;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;

/** Host check: javac -d out HaleySoundTap.java HaleySoundTapTest.java; java -cp out com.local.haley.agent.HaleySoundTapTest */
public final class HaleySoundTapTest {
    public static void main(String[] a) throws Exception {
        HaleySoundTap.heard(new float[]{1f}); // nobody listens: nothing
        List<float[]> got = new ArrayList<>();
        CountDownLatch busy = new CountDownLatch(1), begun = new CountDownLatch(1);
        float[] first = new float[1];
        HaleySoundTap.lend(p -> {
            synchronized (got) { got.add(p); if (got.size() == 1) first[0] = p[0]; }
            begun.countDown();
            try { busy.await(); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        });
        float[] mine = {0.5f, 0.25f};
        HaleySoundTap.heard(mine);
        begun.await();
        check(first[0] == 0.5f && got.get(0) != mine, "a copy arrives");
        long t = System.nanoTime();
        for (int i = 0; i < 1000; i++) HaleySoundTap.heard(mine);
        check(System.nanoTime() - t < 200_000_000L, "a slow listener never holds up the wake loop");
        check(mine[0] == 0.5f, "the wake loop's own audio is untouched");
        busy.countDown();
        Thread.sleep(200);
        synchronized (got) {
            check(got.size() >= 2 && got.size() <= 18, "older pieces dropped: " + got.size());
            for (float[] p : got) check(p[0] == 0f && p[1] == 0f, "wiped after use");
        }
        HaleySoundTap.lend(null);
        int n = got.size();
        HaleySoundTap.heard(mine);
        Thread.sleep(100);
        check(got.size() == n, "stopped");
        CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1), done = new CountDownLatch(3);
        java.util.concurrent.atomic.AtomicInteger generation = new java.util.concurrent.atomic.AtomicInteger(1);
        List<Integer> stamps = new ArrayList<>();
        HaleySoundTap.lendStamped(() -> {
            int atCapture = generation.get();
            return samples -> {
                entered.countDown();
                try { release.await(); } catch (InterruptedException e) { throw new AssertionError(e); }
                stamps.add(atCapture);
                done.countDown();
            };
        });
        HaleySoundTap.heard(mine);
        check(entered.await(3, java.util.concurrent.TimeUnit.SECONDS), "blocked worker started");
        HaleySoundTap.heard(mine);
        generation.incrementAndGet();
        HaleySoundTap.heard(mine);
        release.countDown();
        check(done.await(3, java.util.concurrent.TimeUnit.SECONDS), "queued samples delivered");
        HaleySoundTap.lend(null);
        check(stamps.equals(List.of(1, 1, 2)), "stamp precedes queue: " + stamps);
        System.out.println("PASS");
    }
    private static void check(boolean ok, String what) { if (!ok) throw new AssertionError(what); }
}
