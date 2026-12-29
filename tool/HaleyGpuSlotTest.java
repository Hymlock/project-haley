package com.local.haley.agent;

import java.nio.charset.StandardCharsets;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

/** Host smoke check against the production arbitration and retry classes (no Android/Gradle). */
public final class HaleyGpuSlotTest {
    private static void require(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private static boolean await(CountDownLatch latch) throws InterruptedException {
        return latch.await(3, TimeUnit.SECONDS);
    }

    private static byte[] nativeResult(String result) {
        return result.getBytes(StandardCharsets.UTF_8);
    }

    public static void main(String[] args) throws Exception {
        HaleyModelSlot slot = new HaleyModelSlot();
        CountDownLatch entered = new CountDownLatch(1);
        CountDownLatch mediaClaimed = new CountDownLatch(1);
        CountDownLatch allowCompletion = new CountDownLatch(1);
        AtomicReference<Throwable> childFailure = new AtomicReference<>();
        require(slot.claim(0), "initial warm claim failed");
        require(!slot.claim(0), "nested claim bypassed the slot");
        Thread media = new Thread(() -> {
            entered.countDown();
            try {
                require(slot.claim(3000), "media did not get the released slot");
                try {
                    mediaClaimed.countDown();
                    require(await(allowCompletion), "media completion not signalled");
                } finally {
                    slot.release();
                }
            } catch (Throwable failure) { childFailure.set(failure); }
        });
        media.start();
        try {
            require(await(entered), "media did not start");
            AtomicBoolean backgroundEntered = new AtomicBoolean();
            Thread compare = new Thread(() -> {
                if (slot.claim(0)) {
                    backgroundEntered.set(true);
                    slot.release();
                }
            });
            compare.start();
            compare.join(1000);
            require(!compare.isAlive() && !backgroundEntered.get(), "hearing entered during warm");
        } finally { slot.release(); }
        try {
            require(await(mediaClaimed), "media never claimed the slot");
            require(slot.busy() && !slot.claim(0), "warm entered during media");
            require(!slot.claim(10), "timed wait entered during media");
            AtomicBoolean cancelled = new AtomicBoolean();
            Thread waiter = new Thread(() -> {
                Thread.currentThread().interrupt();
                cancelled.set(!slot.claim(3000) && Thread.currentThread().isInterrupted());
            });
            waiter.start();
            waiter.join(1000);
            require(cancelled.get(), "interrupted waiter did not preserve its interrupt");
        } finally { allowCompletion.countDown(); }
        media.join(3000);
        require(!media.isAlive() && childFailure.get() == null, "media worker failed: " + childFailure.get());
        require(!slot.busy() && slot.claim(0), "slot was not reusable after completion");
        slot.release();

        byte[] resource = nativeResult("-Image engine: CL_MEM_OBJECT_ALLOCATION_FAILURE");
        require(HaleyPictureRetry.onGpu(0, true, false, resource), "first GPU resource error should retry");
        require(!HaleyPictureRetry.onGpu(1, true, false, resource), "retry must be bounded");
        require(!HaleyPictureRetry.onGpu(0, false, false, resource), "CPU errors must not force GPU use");
        require(!HaleyPictureRetry.onGpu(0, true, true, resource), "cancelled work must not retry");
        require(!HaleyPictureRetry.onGpu(0, true, false, nativeResult("-Unsupported picture size.")),
            "unrelated error must not masquerade as resource pressure");
        require(!HaleyPictureRetry.onGpu(0, true, false, nativeResult("+out of memory")),
            "successful output must not be interpreted as an error");
        require(!HaleyPictureRetry.onGpu(0, true, false, null), "unknown failure must not be guessed");
        System.out.println("PASS production GPU model slot and bounded picture retry");
    }
}